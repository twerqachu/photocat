import CPhotoCatCore
import SwiftUI

// MARK: - Shared Card & Slider Helpers

struct ProToolCard<Content: View>: View {
    @EnvironmentObject var state: AppState
    let title: String
    let icon: String
    let toolFlag: UInt32
    @Binding var isExpanded: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        let isModified = state.editParams.isToolModified(toolFlag)
        let isEnabled = (state.editParams.enabled_tools & toolFlag) != 0

        VStack(spacing: 0) {
            HStack(spacing: 7) {
                HStack(spacing: 7) {
                    Image(systemName: icon)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(isModified && isEnabled ? PCTheme.accentWarm : PCTheme.textSecondary)
                        .frame(width: 16)
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(isEnabled ? PCTheme.textPrimary : PCTheme.textMuted)
                    Spacer()
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        isExpanded.toggle()
                    }
                }
                .pointingHand()

                if isModified {
                    Button {
                        state.updateParams({ p in p.resetTool(toolFlag) }, commit: true)
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 10))
                            .foregroundColor(PCTheme.textMuted)
                    }
                    .buttonStyle(.plain)
                    .pointingHand()
                    .help("Reset \(title)")
                }

                Button {
                    state.updateParams({ p in
                        if (p.enabled_tools & toolFlag) != 0 {
                            p.enabled_tools &= ~toolFlag
                        } else {
                            p.enabled_tools |= toolFlag
                        }
                    }, commit: true)
                } label: {
                    Image(systemName: isEnabled ? "eye" : "eye.slash")
                        .font(.system(size: 10))
                        .foregroundColor(isEnabled ? PCTheme.textSecondary : PCTheme.textMuted)
                }
                .accessibilityLabel(isEnabled ? "Turn off \(title)" : "Turn on \(title)")
                .help(isEnabled ? "Turn off \(title)" : "Turn on \(title)")
                .buttonStyle(.plain)
                .pointingHand()

                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(PCTheme.textMuted)
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            isExpanded.toggle()
                        }
                    }
                    .pointingHand()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            if isExpanded {
                PCHairline()
                VStack(alignment: .leading, spacing: 8) {
                    content()
                }
                .padding(10)
            }
        }
        .background(PCTheme.elevatedBg)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isModified && isEnabled ? PCTheme.accentWarm.opacity(0.35) : PCTheme.borderSubtle, lineWidth: 1)
        )
    }
}

private struct ProParamSlider: View {
    @EnvironmentObject var state: AppState
    let label: String
    let keyPath: WritableKeyPath<pc_edit_params_t, Float>
    let toolFlag: UInt32
    let range: ClosedRange<Double>
    var defaultValue: Double = 0
    var precision: Int = 0
    var suffix: String = ""

    var body: some View {
        StudioSlider(
            label: label,
            value: Binding(
                get: { Double(state.editParams[keyPath: keyPath]) },
                set: { v in
                    state.updateParams({ p in
                        p[keyPath: keyPath] = Float(v)
                        p.enabled_tools |= toolFlag
                    }, commit: false)
                }
            ),
            range: range,
            defaultValue: defaultValue,
            precision: precision,
            suffix: suffix,
            onCommit: { state.commitUndoSnapshot() }
        )
    }
}

// MARK: - Camera Calibration Card (RGB Primaries)

struct CalibrationToolCard: View {
    @EnvironmentObject var state: AppState
    let isExpanded: Binding<Bool>

    var body: some View {
        ProToolCard(
            title: "Calibration",
            icon: "dial.medium",
            toolFlag: UInt32(PC_TOOL_CALIBRATION),
            isExpanded: isExpanded
        ) {
            ProParamSlider(label: "Shadow Tint", keyPath: \.cal_shadow_tint, toolFlag: UInt32(PC_TOOL_CALIBRATION), range: -100...100)
            PCHairline()
            ProParamSlider(label: "Red Hue", keyPath: \.cal_red_hue, toolFlag: UInt32(PC_TOOL_CALIBRATION), range: -100...100)
            ProParamSlider(label: "Red Saturation", keyPath: \.cal_red_sat, toolFlag: UInt32(PC_TOOL_CALIBRATION), range: -100...100)
            PCHairline()
            ProParamSlider(label: "Green Hue", keyPath: \.cal_green_hue, toolFlag: UInt32(PC_TOOL_CALIBRATION), range: -100...100)
            ProParamSlider(label: "Green Saturation", keyPath: \.cal_green_sat, toolFlag: UInt32(PC_TOOL_CALIBRATION), range: -100...100)
            PCHairline()
            ProParamSlider(label: "Blue Hue", keyPath: \.cal_blue_hue, toolFlag: UInt32(PC_TOOL_CALIBRATION), range: -100...100)
            ProParamSlider(label: "Blue Saturation", keyPath: \.cal_blue_sat, toolFlag: UInt32(PC_TOOL_CALIBRATION), range: -100...100)
        }
    }
}

// MARK: - Point Color Section (Selective HSL inside Color Card)

struct PointColorSectionView: View {
    @EnvironmentObject var state: AppState

    private func slotBinding(_ slot: Int, _ keyPath: WritableKeyPath<pc_point_color_t, Float>) -> Binding<Double> {
        Binding(
            get: { Double(state.editParams.pointColor(at: slot)[keyPath: keyPath]) },
            set: { newVal in
                state.updateParams({ p in
                    var pc = p.pointColor(at: slot)
                    pc.enabled = 1
                    pc[keyPath: keyPath] = Float(newVal)
                    p.setPointColor(pc, at: slot)
                    p.enabled_tools |= UInt32(PC_TOOL_POINT_COLOR)
                }, commit: false)
            }
        )
    }

    var body: some View {
        let slot = max(0, min(Int(PC_MAX_POINT_COLORS) - 1, state.activePointColorSlot))
        let pc = state.editParams.pointColor(at: slot)

        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text("Point Color")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(PCTheme.textSecondary)
                Spacer()
                Button {
                    let next = !state.isPickingPointColor
                    state.clearInteractiveCanvasTools()
                    state.isPickingPointColor = next
                } label: {
                    Image(systemName: "eyedropper")
                        .font(.system(size: 10.5))
                        .foregroundColor(state.isPickingPointColor ? PCTheme.accentForeground : PCTheme.accentWarm)
                        .frame(width: 22, height: 20)
                        .background(RoundedRectangle(cornerRadius: 4).fill(state.isPickingPointColor ? PCTheme.accentWarm : PCTheme.cardBg))
                }
                .buttonStyle(.plain)
                .pointingHand()
                .help("Pick color from photo")
            }

            HStack(spacing: 6) {
                ForEach(0..<Int(PC_MAX_POINT_COLORS), id: \.self) { i in
                    let item = state.editParams.pointColor(at: i)
                    let active = (i == slot)
                    let swatchColor = item.enabled != 0
                        ? Color(hue: Double(item.src_h) / 360.0, saturation: max(0.25, Double(item.src_s)), brightness: max(0.45, min(1.0, Double(item.src_l) * 1.4)))
                        : PCTheme.cardBg
                    Button {
                        state.activePointColorSlot = i
                    } label: {
                        Circle()
                            .fill(swatchColor)
                            .frame(width: 20, height: 20)
                            .overlay(
                                Circle().strokeBorder(active ? PCTheme.accentWarm : PCTheme.borderSubtle, lineWidth: active ? 2 : 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .pointingHand()
                }
                Spacer()
                if pc.enabled != 0 {
                    Button("Clear") {
                        state.updateParams({ p in
                            var empty = pc_point_color_t()
                            empty.range = 45
                            p.setPointColor(empty, at: slot)
                        }, commit: true)
                    }
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(PCTheme.textMuted)
                    .buttonStyle(.plain)
                    .pointingHand()
                }
            }

            if pc.enabled != 0 {
                StudioSlider(label: "Range", value: slotBinding(slot, \.range), range: 10...100, defaultValue: 45, onCommit: { state.commitUndoSnapshot() })
                StudioSlider(label: "Hue Shift", value: slotBinding(slot, \.shift_h), range: -100...100, defaultValue: 0, onCommit: { state.commitUndoSnapshot() })
                StudioSlider(label: "Sat Shift", value: slotBinding(slot, \.shift_s), range: -100...100, defaultValue: 0, onCommit: { state.commitUndoSnapshot() })
                StudioSlider(label: "Lum Shift", value: slotBinding(slot, \.shift_l), range: -100...100, defaultValue: 0, onCommit: { state.commitUndoSnapshot() })
            }
        }
    }
}

// MARK: - Local Masking Engine Card

struct MasksToolCard: View {
    @EnvironmentObject var state: AppState
    let isExpanded: Binding<Bool>

    private func maskBinding(_ idx: Int, _ keyPath: WritableKeyPath<pc_mask_layer_t, Float>) -> Binding<Double> {
        Binding(
            get: {
                guard idx >= 0, idx < Int(state.editParams.mask_count) else { return 0 }
                return Double(state.editParams.maskLayer(at: idx)[keyPath: keyPath])
            },
            set: { val in
                guard idx >= 0, idx < Int(state.editParams.mask_count) else { return }
                state.updateParams({ p in
                    var m = p.maskLayer(at: idx)
                    m[keyPath: keyPath] = Float(val)
                    p.setMaskLayer(m, at: idx)
                    p.enabled_tools |= UInt32(PC_TOOL_MASKS)
                }, commit: false)
            }
        )
    }

    var body: some View {
        let count = Int(state.editParams.mask_count)
        ProToolCard(
            title: "Masks",
            icon: "circle.lefthalf.filled",
            toolFlag: UInt32(PC_TOOL_MASKS),
            isExpanded: isExpanded
        ) {
            HStack(spacing: 6) {
                Menu {
                    Button("Brush") { state.addMask(type: Int32(PC_MASK_BRUSH)) }
                    Button("Linear Gradient") { state.addMask(type: Int32(PC_MASK_LINEAR)) }
                    Button("Radial Gradient") { state.addMask(type: Int32(PC_MASK_RADIAL)) }
                    Divider()
                    Button("Luminance Range") { state.addMask(type: Int32(PC_MASK_LUMA_RANGE)) }
                    Button("Color Range") { state.addMask(type: Int32(PC_MASK_COLOR_RANGE)) }
                    Divider()
                    Button("AI Subject (Vision)") { state.addMask(type: Int32(PC_MASK_AI_SUBJECT)) }
                    Button("AI Sky") { state.addMask(type: Int32(PC_MASK_AI_SKY)) }
                    Button("AI Depth") { state.addMask(type: Int32(PC_MASK_AI_DEPTH)) }
                } label: {
                    Label("Add Mask", systemImage: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(PCTheme.accentForeground)
                        .frame(maxWidth: .infinity)
                        .frame(height: 24)
                        .background(PCTheme.accentWarm)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .menuStyle(.borderlessButton)
                .fixedSize(horizontal: false, vertical: true)
                .pointingHand()

                Button {
                    state.applyAutoLayers()
                } label: {
                    Label("Auto", systemImage: "wand.and.stars")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(PCTheme.textPrimary)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(PCTheme.cardBg)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(PCTheme.borderSubtle, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .pointingHand()
                .help("Automatically create Sky / Subject / Background / Shadows / Highlights layers")

                Button {
                    state.showMaskOverlay.toggle()
                } label: {
                    Image(systemName: state.showMaskOverlay ? "eye.fill" : "eye.slash")
                        .font(.system(size: 11))
                        .foregroundColor(state.showMaskOverlay ? PCTheme.rejectRed : PCTheme.textSecondary)
                        .frame(width: 28, height: 24)
                        .background(state.showMaskOverlay ? PCTheme.rejectRed.opacity(0.18) : PCTheme.cardBg)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .pointingHand()
                .help("Show Red Mask Overlay")
            }

            if count > 0 {
                VStack(spacing: 4) {
                    ForEach(0..<count, id: \.self) { idx in
                        let m = state.editParams.maskLayer(at: idx)
                        let selected = state.activeMaskIndex == idx
                        HStack(spacing: 6) {
                            Button {
                                state.updateParams({ p in
                                    var copy = p.maskLayer(at: idx)
                                    copy.enabled = copy.enabled != 0 ? 0 : 1
                                    p.setMaskLayer(copy, at: idx)
                                }, commit: true)
                            } label: {
                                Image(systemName: m.enabled != 0 ? "eye" : "eye.slash")
                                    .font(.system(size: 10))
                                    .foregroundColor(m.enabled != 0 ? PCTheme.accentWarm : PCTheme.textMuted)
                            }
                            .accessibilityLabel(m.enabled != 0 ? "Hide mask" : "Show mask")
                            .help(m.enabled != 0 ? "Hide mask" : "Show mask")
                            .buttonStyle(.plain)
                            .pointingHand()

                            Text(cString(m.name).isEmpty ? "Mask \(idx + 1)" : cString(m.name))
                                .font(.system(size: 10.5, weight: selected ? .semibold : .regular))
                                .foregroundColor(selected ? PCTheme.textPrimary : PCTheme.textSecondary)
                                .lineLimit(1)
                            if m.is_auto != 0 {
                                Text("AUTO")
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundColor(PCTheme.accentWarm)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(PCTheme.accentWarmSoft))
                            }
                            Spacer()

                            Button {
                                state.updateParams({ p in
                                    var copy = p.maskLayer(at: idx)
                                    copy.inverted = copy.inverted != 0 ? 0 : 1
                                    p.setMaskLayer(copy, at: idx)
                                }, commit: true)
                                if state.showMaskOverlay { state.refreshMaskOverlay() }
                            } label: {
                                Image(systemName: "circle.righthalf.filled.inverse")
                                    .font(.system(size: 10))
                                    .foregroundColor(m.inverted != 0 ? PCTheme.accentWarm : PCTheme.textMuted)
                            }
                            .buttonStyle(.plain)
                            .pointingHand()
                            .help("Invert Mask")

                            Button {
                                state.updateParams({ p in
                                    p.removeMaskLayer(at: idx)
                                }, commit: true)
                                if state.activeMaskIndex == idx {
                                    state.activeMaskIndex = count > 1 ? max(0, idx - 1) : nil
                                }
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 10))
                                    .foregroundColor(PCTheme.textMuted)
                            }
                            .accessibilityLabel("Delete mask")
                            .help("Delete mask")
                            .buttonStyle(.plain)
                            .pointingHand()
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 5)
                        .background(selected ? PCTheme.accentWarmSoft : PCTheme.cardBg)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(selected ? PCTheme.accentWarm.opacity(0.55) : PCTheme.borderSubtle, lineWidth: 1))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            state.activeMaskIndex = idx
                            if state.showMaskOverlay { state.refreshMaskOverlay() }
                        }
                    }
                }

                if let selIdx = state.activeMaskIndex, selIdx >= 0, selIdx < count {
                    let m = state.editParams.maskLayer(at: selIdx)
                    PCHairline()

                    if selIdx > 0 {
                        Picker("Combine", selection: Binding(
                            get: { Int(m.combine_op) },
                            set: { op in
                                state.updateParams({ p in
                                    var copy = p.maskLayer(at: selIdx)
                                    copy.combine_op = Int32(op)
                                    p.setMaskLayer(copy, at: selIdx)
                                }, commit: true)
                            }
                        )) {
                            Text("Add").tag(Int(PC_MASK_OP_ADD))
                            Text("Sub").tag(Int(PC_MASK_OP_SUBTRACT))
                            Text("Int").tag(Int(PC_MASK_OP_INTERSECT))
                        }
                        .pickerStyle(.segmented)
                    }

                    if m.type == Int32(PC_MASK_BRUSH) {
                        HStack(spacing: 6) {
                            Button {
                                let next = !state.isPaintingMask || state.maskBrushErase
                                state.clearInteractiveCanvasTools()
                                state.maskBrushErase = false
                                state.isPaintingMask = next
                            } label: {
                                Text("Paint")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(state.isPaintingMask && !state.maskBrushErase ? PCTheme.accentForeground : PCTheme.textSecondary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 4)
                                    .background(state.isPaintingMask && !state.maskBrushErase ? PCTheme.accentWarm : PCTheme.cardBg)
                                    .clipShape(RoundedRectangle(cornerRadius: 5))
                            }
                            .buttonStyle(.plain)
                            .pointingHand()

                            Button {
                                let next = !state.isPaintingMask || !state.maskBrushErase
                                state.clearInteractiveCanvasTools()
                                state.maskBrushErase = true
                                state.isPaintingMask = next
                            } label: {
                                Text("Erase")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(state.isPaintingMask && state.maskBrushErase ? PCTheme.accentForeground : PCTheme.textSecondary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 4)
                                    .background(state.isPaintingMask && state.maskBrushErase ? PCTheme.accentWarm : PCTheme.cardBg)
                                    .clipShape(RoundedRectangle(cornerRadius: 5))
                            }
                            .buttonStyle(.plain)
                            .pointingHand()
                        }
                        StudioSlider(label: "Brush Size", value: $state.maskBrushSize, range: 8...140, defaultValue: 36)
                    }

                    StudioSlider(label: "Opacity", value: maskBinding(selIdx, \.opacity), range: 0...100, defaultValue: 100, suffix: "%", onCommit: { state.commitUndoSnapshot() })
                    StudioSlider(label: "Feather", value: maskBinding(selIdx, \.feather), range: 0...100, defaultValue: 45, onCommit: { state.commitUndoSnapshot() })

                    if m.type == Int32(PC_MASK_LUMA_RANGE) || m.type == Int32(PC_MASK_AI_DEPTH) {
                        StudioSlider(label: "Min", value: maskBinding(selIdx, \.range_min), range: 0...1, defaultValue: 0, precision: 2, onCommit: { state.commitUndoSnapshot() })
                        StudioSlider(label: "Max", value: maskBinding(selIdx, \.range_max), range: 0...1, defaultValue: 1, precision: 2, onCommit: { state.commitUndoSnapshot() })
                        if m.type == Int32(PC_MASK_LUMA_RANGE) {
                            Toggle("Edge-Aware Base", isOn: Binding(
                                get: { m.luma_use_base != 0 },
                                set: { on in
                                    state.updateParams({ p in
                                        var copy = p.maskLayer(at: selIdx)
                                        copy.luma_use_base = on ? 1 : 0
                                        p.setMaskLayer(copy, at: selIdx)
                                    }, commit: true)
                                    if state.showMaskOverlay { state.refreshMaskOverlay() }
                                }
                            ))
                            .font(.system(size: 10.5))
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                        }
                    } else if m.type == Int32(PC_MASK_COLOR_RANGE) {
                        StudioSlider(label: "Hue", value: maskBinding(selIdx, \.range_hue), range: 0...360, defaultValue: 210, suffix: "°", onCommit: { state.commitUndoSnapshot() })
                        StudioSlider(label: "Width", value: maskBinding(selIdx, \.range_hue_width), range: 5...180, defaultValue: 35, suffix: "°", onCommit: { state.commitUndoSnapshot() })
                    }

                    PCHairline()
                    StudioSlider(label: "Exposure", value: maskBinding(selIdx, \.exposure), range: -3...3, defaultValue: 0, precision: 2, onCommit: { state.commitUndoSnapshot() })
                    StudioSlider(label: "Contrast", value: maskBinding(selIdx, \.contrast), range: -100...100, defaultValue: 0, onCommit: { state.commitUndoSnapshot() })
                    StudioSlider(label: "Highlights", value: maskBinding(selIdx, \.highlights), range: -100...100, defaultValue: 0, onCommit: { state.commitUndoSnapshot() })
                    StudioSlider(label: "Shadows", value: maskBinding(selIdx, \.shadows), range: -100...100, defaultValue: 0, onCommit: { state.commitUndoSnapshot() })
                    StudioSlider(label: "Whites", value: maskBinding(selIdx, \.whites), range: -100...100, defaultValue: 0, onCommit: { state.commitUndoSnapshot() })
                    StudioSlider(label: "Blacks", value: maskBinding(selIdx, \.blacks), range: -100...100, defaultValue: 0, onCommit: { state.commitUndoSnapshot() })
                    StudioSlider(label: "Temp", value: maskBinding(selIdx, \.temperature), range: -100...100, defaultValue: 0, onCommit: { state.commitUndoSnapshot() })
                    StudioSlider(label: "Tint", value: maskBinding(selIdx, \.tint), range: -100...100, defaultValue: 0, onCommit: { state.commitUndoSnapshot() })
                    StudioSlider(label: "Dehaze", value: maskBinding(selIdx, \.dehaze), range: 0...100, defaultValue: 0, onCommit: { state.commitUndoSnapshot() })
                    StudioSlider(label: "Vibrance", value: maskBinding(selIdx, \.vibrance), range: -100...100, defaultValue: 0, onCommit: { state.commitUndoSnapshot() })
                    StudioSlider(label: "Saturation", value: maskBinding(selIdx, \.saturation), range: -100...100, defaultValue: 0, onCommit: { state.commitUndoSnapshot() })
                    StudioSlider(label: "Structure", value: maskBinding(selIdx, \.structure), range: -100...100, defaultValue: 0, onCommit: { state.commitUndoSnapshot() })
                    StudioSlider(label: "Sharpness", value: maskBinding(selIdx, \.sharpen), range: 0...100, defaultValue: 0, onCommit: { state.commitUndoSnapshot() })
                    StudioSlider(label: "Denoise", value: maskBinding(selIdx, \.denoise), range: 0...100, defaultValue: 0, onCommit: { state.commitUndoSnapshot() })
                }
            }
        }
    }
}

// MARK: - AI Lens Blur Card (Depth Anything V2)

struct LensBlurToolCard: View {
    @EnvironmentObject var state: AppState
    let isExpanded: Binding<Bool>

    var body: some View {
        ProToolCard(
            title: "Lens Blur",
            icon: "camera.aperture",
            toolFlag: UInt32(PC_TOOL_LENS_BLUR),
            isExpanded: isExpanded
        ) {
            ProParamSlider(label: "Blur Amount", keyPath: \.lens_blur_amount, toolFlag: UInt32(PC_TOOL_LENS_BLUR), range: 0...100)
            ProParamSlider(label: "Focus Range", keyPath: \.lens_blur_focus_range, toolFlag: UInt32(PC_TOOL_LENS_BLUR), range: 0...100, defaultValue: 25)
            ProParamSlider(label: "Bokeh Boost", keyPath: \.lens_blur_bokeh_boost, toolFlag: UInt32(PC_TOOL_LENS_BLUR), range: 0...100, defaultValue: 30)
            Button {
                let next = !state.isPickingLensFocus
                state.clearInteractiveCanvasTools()
                state.isPickingLensFocus = next
            } label: {
                Label(state.isPickingLensFocus ? "Click Subject on Photo..." : "Set Focus Point", systemImage: "scope")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(state.isPickingLensFocus ? PCTheme.accentForeground : PCTheme.textPrimary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(state.isPickingLensFocus ? PCTheme.accentWarm : PCTheme.cardBg)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .pointingHand()
        }
    }
}

// MARK: - GenErase Card (LaMa ONNX)

struct GenEraseToolCard: View {
    @EnvironmentObject var state: AppState
    let isExpanded: Binding<Bool>

    var body: some View {
        let count = Int(state.editParams.erase_stroke_count)
        ProToolCard(
            title: "GenErase",
            icon: "eraser",
            toolFlag: UInt32(PC_TOOL_ERASE),
            isExpanded: isExpanded
        ) {
            Button {
                let next = !state.isErasingObjects
                state.clearInteractiveCanvasTools()
                state.isErasingObjects = next
            } label: {
                Label(state.isErasingObjects ? "Painting Erase Mask..." : "Erase Brush", systemImage: "paintbrush.pointed")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(state.isErasingObjects ? PCTheme.accentForeground : PCTheme.textPrimary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(state.isErasingObjects ? PCTheme.accentWarm : PCTheme.cardBg)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .pointingHand()

            StudioSlider(label: "Brush Size", value: $state.eraseBrushSize, range: 8...140, defaultValue: 28)

            if count > 0 {
                HStack(spacing: 6) {
                    Text("\(count) stroke\(count == 1 ? "" : "s")")
                        .font(.system(size: 10))
                        .foregroundColor(PCTheme.textMuted)
                    Spacer()
                    Button("Undo") {
                        state.updateParams({ p in p.undoLastEraseStroke() }, commit: true)
                    }
                    .font(.system(size: 10, weight: .medium))
                    .buttonStyle(.plain)
                    .foregroundColor(PCTheme.textSecondary)
                    .pointingHand()
                    Button("Clear") {
                        state.updateParams({ p in p.erase_stroke_count = 0 }, commit: true)
                    }
                    .font(.system(size: 10, weight: .medium))
                    .buttonStyle(.plain)
                    .foregroundColor(PCTheme.rejectRed)
                    .pointingHand()
                }
            }
        }
    }
}
