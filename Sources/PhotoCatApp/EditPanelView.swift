import CPhotoCatCore
import SwiftUI

struct EditPanelView: View {
    @EnvironmentObject var state: AppState
    @State private var panelTab: PanelTab = .tools
    @State private var isPresetsExpanded = true
    @State private var expandedTools: Set<UInt32> = [UInt32(PC_TOOL_DEVELOP)]
    @State private var hslMode: Int = 0 // 0=Hue, 1=Sat, 2=Lum
    @State private var bwMode: Int = 0  // 0=Lum, 1=Sat
    @State private var colorBalRange: Int = 1 // 0=Shadows, 1=Midtones, 2=Highlights
    @State private var devCurvesOpen = false
    @State private var devSharpOpen = false
    @State private var devNoiseOpen = false
    @State private var devOpticsOpen = false
    @State private var devTransformOpen = false
    @State private var showMoreTools = false
    @State private var showSnapshotsPopover = false
    @State private var showPhotoInfoPopover = false
    @State private var newSnapshotName = ""

    enum PanelTab: String, CaseIterable {
        case tools = "Adjust"
        case edits = "Edits"
    }

    private let colorBands: [(String, Color)] = [
        ("Red", Color(red: 0.95, green: 0.28, blue: 0.28)),
        ("Orange", Color(red: 0.96, green: 0.56, blue: 0.20)),
        ("Yellow", Color(red: 0.96, green: 0.86, blue: 0.25)),
        ("Green", Color(red: 0.32, green: 0.82, blue: 0.36)),
        ("Cyan", Color(red: 0.24, green: 0.84, blue: 0.84)),
        ("Blue", Color(red: 0.32, green: 0.56, blue: 0.98)),
        ("Purple", Color(red: 0.62, green: 0.38, blue: 0.96)),
        ("Magenta", Color(red: 0.92, green: 0.34, blue: 0.78))
    ]

    private let allToolFlags: [UInt32] = [
        UInt32(PC_TOOL_AI_RETOUCH),
        UInt32(PC_TOOL_DEVELOP), UInt32(PC_TOOL_MASKS), UInt32(PC_TOOL_ERASE),
        UInt32(PC_TOOL_LENS_BLUR), UInt32(PC_TOOL_PORTRAIT),
        UInt32(PC_TOOL_COLOR), UInt32(PC_TOOL_POINT_COLOR), UInt32(PC_TOOL_CALIBRATION),
        UInt32(PC_TOOL_BW), UInt32(PC_TOOL_CROP), UInt32(PC_TOOL_STRUCTURE),
        UInt32(PC_TOOL_DETAILS), UInt32(PC_TOOL_DENOISE), UInt32(PC_TOOL_AI_DENOISE),
        UInt32(PC_TOOL_LANDSCAPE), UInt32(PC_TOOL_VIGNETTE),
        UInt32(PC_TOOL_SUNRAYS), UInt32(PC_TOOL_DRAMATIC), UInt32(PC_TOOL_MOOD),
        UInt32(PC_TOOL_TONING), UInt32(PC_TOOL_MATTE),
        UInt32(PC_TOOL_GLOW), UInt32(PC_TOOL_GRAIN), UInt32(PC_TOOL_ATMOSPHERE),
        UInt32(PC_TOOL_HIGH_KEY), UInt32(PC_TOOL_RELIGHT),
        UInt32(PC_TOOL_SUPERCONTRAST), UInt32(PC_TOOL_COLOR_HARMONY), UInt32(PC_TOOL_DODGE_BURN)
    ]

    private var modifiedCount: Int {
        allToolFlags.filter { state.editParams.isToolModified($0) }.count
    }

    private func expandedBinding(_ flag: UInt32) -> Binding<Bool> {
        Binding(
            get: { expandedTools.contains(flag) },
            set: { open in
                if open { expandedTools.insert(flag) } else { expandedTools.remove(flag) }
                if flag == UInt32(PC_TOOL_CROP) {
                    state.isCropToolExpanded = open
                    if open {
                        state.isPlacingVignetteCenter = false
                        state.isPlacingSunCenter = false
                        state.isDodgeBurnActive = false
                        // Brushes work on the cropped frame, which is not the one on screen while cropping
                        state.isPaintingMask = false
                        state.isErasingObjects = false
                        state.isPickingLensFocus = false
                    }
                }
                if !open && flag == UInt32(PC_TOOL_VIGNETTE) { state.isPlacingVignetteCenter = false }
                if !open && flag == UInt32(PC_TOOL_SUNRAYS) { state.isPlacingSunCenter = false }
                if !open && flag == UInt32(PC_TOOL_DODGE_BURN) { state.isDodgeBurnActive = false }
                if !open && flag == UInt32(PC_TOOL_MASKS) { state.isPaintingMask = false }
                if !open && flag == UInt32(PC_TOOL_ERASE) { state.isErasingObjects = false }
                if !open && flag == UInt32(PC_TOOL_LENS_BLUR) { state.isPickingLensFocus = false }
                if !open && flag == UInt32(PC_TOOL_POINT_COLOR) { state.isPickingPointColor = false }
            }
        )
    }

    private let coreFlags: [UInt32] = [
        UInt32(PC_TOOL_AI_RETOUCH),
        UInt32(PC_TOOL_DEVELOP), UInt32(PC_TOOL_MASKS), UInt32(PC_TOOL_ERASE),
        UInt32(PC_TOOL_LENS_BLUR), UInt32(PC_TOOL_PORTRAIT), UInt32(PC_TOOL_COLOR),
        UInt32(PC_TOOL_CROP), UInt32(PC_TOOL_STRUCTURE), UInt32(PC_TOOL_DETAILS),
        UInt32(PC_TOOL_DENOISE), UInt32(PC_TOOL_LANDSCAPE), UInt32(PC_TOOL_VIGNETTE)
    ]
    private let moreFlags: [UInt32] = [
        UInt32(PC_TOOL_CALIBRATION),
        UInt32(PC_TOOL_BW), UInt32(PC_TOOL_SUNRAYS), UInt32(PC_TOOL_DRAMATIC),
        UInt32(PC_TOOL_MOOD), UInt32(PC_TOOL_TONING), UInt32(PC_TOOL_MATTE),
        UInt32(PC_TOOL_GLOW), UInt32(PC_TOOL_GRAIN), UInt32(PC_TOOL_ATMOSPHERE),
        UInt32(PC_TOOL_HIGH_KEY), UInt32(PC_TOOL_RELIGHT),
        UInt32(PC_TOOL_SUPERCONTRAST), UInt32(PC_TOOL_COLOR_HARMONY), UInt32(PC_TOOL_DODGE_BURN)
    ]

    private func shouldShow(_ flag: UInt32) -> Bool {
        panelTab == .tools || state.editParams.isToolModified(flag)
    }

    private func shouldShowToolCard(_ flag: UInt32) -> Bool {
        if flag == UInt32(PC_TOOL_AI_RETOUCH) {
            return panelTab == .edits && state.editParams.isToolModified(flag)
        }
        return shouldShow(flag)
    }

    private func shouldShowSecondaryTool(_ flag: UInt32) -> Bool {
        if panelTab == .edits {
            return state.editParams.isToolModified(flag)
        }
        return showMoreTools || state.editParams.isToolModified(flag)
    }

    private func hasAnyVisible(_ flags: [UInt32]) -> Bool {
        flags.contains { shouldShowToolCard($0) }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Compact histogram + Adjust / Edits switcher + overflow menu
            VStack(spacing: 8) {
                LiveHistogramView(
                    displayStore: state.displayStore,
                    showClipping: state.showClippingOverlay,
                    onToggleClipping: { state.showClippingOverlay.toggle() }
                )
                .frame(maxWidth: .infinity)

                HStack(spacing: 6) {
                    HStack(spacing: 2) {
                        ForEach(PanelTab.allCases, id: \.self) { tab in
                            let active = panelTab == tab
                            Button {
                                panelTab = tab
                            } label: {
                                HStack(spacing: 4) {
                                    Text(tab.rawValue)
                                    if tab == .edits && modifiedCount > 0 {
                                        Text("\(modifiedCount)")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundColor(PCTheme.accentForeground)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(PCTheme.accentWarm)
                                            .clipShape(Capsule())
                                    }
                                }
                                .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                                .foregroundColor(active ? .white : PCTheme.textMuted)
                                .frame(maxWidth: .infinity)
                                .frame(height: 24)
                                .background(active ? PCTheme.elevatedBg : Color.clear)
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .pointingHand()
                        }
                    }
                    .padding(2)
                    .background(PCTheme.canvasBg)
                    .clipShape(RoundedRectangle(cornerRadius: 6))

                    Menu {
                        Button {
                            showSnapshotsPopover = true
                        } label: {
                            Label(
                                state.snapshots.isEmpty ? "Snapshots... (⇧⌘S)" : "Snapshots (\(state.snapshots.count))...",
                                systemImage: state.snapshots.isEmpty ? "bookmark" : "bookmark.fill"
                            )
                        }
                        Button {
                            state.openSyncSheet()
                        } label: {
                            Label("Sync Adjustments... (⌥⇧⌘S)", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .disabled(state.activePhoto == nil)
                        Button {
                            showPhotoInfoPopover = true
                        } label: {
                            Label("Photo Info...", systemImage: "info.circle")
                        }
                        .disabled(state.activePhoto == nil)
                        if !expandedTools.isEmpty {
                            Divider()
                            Button {
                                withAnimation(.easeInOut(duration: 0.14)) {
                                    expandedTools.removeAll()
                                    state.isCropToolExpanded = false
                                    state.isPlacingVignetteCenter = false
                                    state.isPlacingSunCenter = false
                                    state.isDodgeBurnActive = false
                                    state.isPickingWB = false
                                }
                            } label: {
                                Label("Collapse All Tools", systemImage: "rectangle.compress.vertical")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 12.5))
                            .foregroundColor(PCTheme.textSecondary)
                            .frame(width: 26, height: 26)
                            .background(RoundedRectangle(cornerRadius: 6).fill(PCTheme.cardBg))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(PCTheme.borderSubtle, lineWidth: 1))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .pointingHand()
                    .help("More Actions (Snapshots, Sync, Info)")
                    .popover(isPresented: $showSnapshotsPopover, arrowEdge: .leading) {
                        snapshotsPopoverContent
                    }
                    .popover(isPresented: $showPhotoInfoPopover, arrowEdge: .leading) {
                        photoInfoPopoverContent
                    }
                }

                if state.selectedPhotoIDs.count > 1 {
                    HStack(spacing: 6) {
                        Image(systemName: "square.stack.3d.up.fill")
                            .font(.system(size: 10))
                            .foregroundColor(PCTheme.accentWarm)
                        Text("Applying to \(state.selectedPhotoIDs.count) selected")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(PCTheme.accentWarm)
                        Spacer()
                        if let photo = state.activePhoto {
                            Button("Only This") {
                                state.selectedPhotoIDs = [photo.id]
                            }
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(PCTheme.textSecondary)
                            .buttonStyle(.plain)
                            .pointingHand()
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4.5)
                    .background(PCTheme.accentWarmSoft)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(PCTheme.accentWarm.opacity(0.32), lineWidth: 1))
                }
            }
            .padding(12)

            PCHairline()

            // 4 Luminar Neo Tool Categories (23 Tools)
            ScrollViewReader { proxy in
            ScrollView {
                let anyVisible = hasAnyVisible(allToolFlags)
                let historySteps = (panelTab == .edits) ? state.editHistorySteps : []
                VStack(alignment: .leading, spacing: 8) {
                    if panelTab == .edits && (modifiedCount > 0 || state.canUndo || state.canRedo) {
                        // Quick Rollback Bar (Undo / Redo / Revert All)
                        HStack(spacing: 6) {
                            Button {
                                PCHaptics.tap()
                                state.undo()
                            } label: {
                                Label("Undo", systemImage: "arrow.uturn.backward")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundColor(state.canUndo ? PCTheme.textPrimary : PCTheme.textMuted)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 5.5)
                                    .background(PCTheme.cardBg)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(PCTheme.borderSubtle, lineWidth: 1))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(!state.canUndo)

                            Button {
                                PCHaptics.tap()
                                state.redo()
                            } label: {
                                Label("Redo", systemImage: "arrow.uturn.forward")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundColor(state.canRedo ? PCTheme.textPrimary : PCTheme.textMuted)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 5.5)
                                    .background(PCTheme.cardBg)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(PCTheme.borderSubtle, lineWidth: 1))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(!state.canRedo)

                            Button { state.resetAllEdits() } label: {
                                Label("Revert", systemImage: "arrow.counterclockwise")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundColor(modifiedCount > 0 ? PCTheme.rejectRed : PCTheme.textMuted)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 5.5)
                                    .background(modifiedCount > 0 ? PCTheme.rejectRed.opacity(0.12) : PCTheme.cardBg)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(modifiedCount > 0 ? PCTheme.rejectRed.opacity(0.32) : PCTheme.borderSubtle, lineWidth: 1))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(modifiedCount == 0)
                        }

                        // Clickable History Timeline (newest at top)
                        if historySteps.count > 1 {
                            sectionLabel("HISTORY").padding(.top, 2)
                            VStack(spacing: 1) {
                                ForEach(historySteps.reversed()) { step in
                                    Button {
                                        state.revertToHistoryIndex(step.id)
                                    } label: {
                                        HStack(spacing: 7) {
                                            Circle()
                                                .fill(step.isCurrent ? PCTheme.accentWarm : (step.isUndone ? PCTheme.textMuted.opacity(0.3) : PCTheme.textSecondary.opacity(0.55)))
                                                .frame(width: 5.5, height: 5.5)
                                            Text(step.label)
                                                .font(.system(size: 11, weight: step.isCurrent ? .semibold : .regular))
                                                .foregroundColor(step.isCurrent ? .white : (step.isUndone ? PCTheme.textMuted : PCTheme.textSecondary))
                                                .lineLimit(1)
                                                .truncationMode(.tail)
                                            Spacer()
                                            if step.isCurrent {
                                                Text("NOW")
                                                    .font(.system(size: 10, weight: .bold))
                                                    .foregroundColor(PCTheme.accentWarm)
                                            }
                                        }
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 5)
                                        .background(step.isCurrent ? PCTheme.elevatedBg : Color.clear)
                                        .clipShape(RoundedRectangle(cornerRadius: 5))
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .pointingHand()
                                    .help(step.label)
                                }
                            }
                            .padding(4)
                            .background(PCTheme.cardBg)
                            .clipShape(RoundedRectangle(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(PCTheme.borderSubtle, lineWidth: 1))
                        }
                    }

                    if panelTab == .edits && modifiedCount == 0 && historySteps.count <= 1 {
                        VStack(spacing: 8) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 24))
                                .foregroundColor(PCTheme.textMuted)
                            Text("No edits")
                                .font(.system(size: 11.5))
                                .foregroundColor(PCTheme.textMuted)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 44)
                    } else if anyVisible {
                        if panelTab == .tools {
                            PresetsSectionCard(isExpanded: $isPresetsExpanded)
                                .id("presets_section_top")
                        }
                        if hasAnyVisible(coreFlags) {
                            if shouldShowToolCard(UInt32(PC_TOOL_AI_RETOUCH)) { aiRetouchCard.id(UInt32(PC_TOOL_AI_RETOUCH)) }
                            if shouldShow(UInt32(PC_TOOL_DEVELOP)) { developCard.id(UInt32(PC_TOOL_DEVELOP)) }
                            if shouldShow(UInt32(PC_TOOL_MASKS)) { MasksToolCard(isExpanded: expandedBinding(UInt32(PC_TOOL_MASKS))).id(UInt32(PC_TOOL_MASKS)) }
                            if shouldShow(UInt32(PC_TOOL_ERASE)) { GenEraseToolCard(isExpanded: expandedBinding(UInt32(PC_TOOL_ERASE))).id(UInt32(PC_TOOL_ERASE)) }
                            if shouldShow(UInt32(PC_TOOL_LENS_BLUR)) { LensBlurToolCard(isExpanded: expandedBinding(UInt32(PC_TOOL_LENS_BLUR))).id(UInt32(PC_TOOL_LENS_BLUR)) }
                            if shouldShow(UInt32(PC_TOOL_PORTRAIT)) { portraitRetouchCard.id(UInt32(PC_TOOL_PORTRAIT)) }
                            if shouldShow(UInt32(PC_TOOL_COLOR)) { colorCard.id(UInt32(PC_TOOL_COLOR)) }
                            if shouldShow(UInt32(PC_TOOL_CROP)) { cropCard.id(UInt32(PC_TOOL_CROP)) }
                            if shouldShow(UInt32(PC_TOOL_STRUCTURE)) { structureCard.id(UInt32(PC_TOOL_STRUCTURE)) }
                            if shouldShow(UInt32(PC_TOOL_DETAILS)) { detailsCard.id(UInt32(PC_TOOL_DETAILS)) }
                            if shouldShow(UInt32(PC_TOOL_DENOISE)) { denoiseCard.id(UInt32(PC_TOOL_DENOISE)) }
                            if shouldShow(UInt32(PC_TOOL_LANDSCAPE)) { landscapeCard.id(UInt32(PC_TOOL_LANDSCAPE)) }
                            if shouldShow(UInt32(PC_TOOL_VIGNETTE)) { vignetteCard.id(UInt32(PC_TOOL_VIGNETTE)) }
                        }

                        if panelTab == .tools {
                            let hiddenSecondaryCount = moreFlags.filter { !state.editParams.isToolModified($0) }.count
                            Button {
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    showMoreTools.toggle()
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: showMoreTools ? "chevron.down" : "chevron.right")
                                        .font(.system(size: 10, weight: .bold))
                                    Text(showMoreTools ? "Hide More Tools" : "More Tools (\(hiddenSecondaryCount))")
                                        .font(.system(size: 11, weight: .semibold))
                                    Spacer()
                                }
                                .foregroundColor(PCTheme.textMuted)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(PCTheme.cardBg.opacity(0.6))
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .pointingHand()
                            .padding(.top, 4)
                        }

                        if shouldShowSecondaryTool(UInt32(PC_TOOL_CALIBRATION)) { CalibrationToolCard(isExpanded: expandedBinding(UInt32(PC_TOOL_CALIBRATION))).id(UInt32(PC_TOOL_CALIBRATION)) }
                        if shouldShowSecondaryTool(UInt32(PC_TOOL_BW)) { bwCard.id(UInt32(PC_TOOL_BW)) }
                        if shouldShowSecondaryTool(UInt32(PC_TOOL_SUNRAYS)) { sunraysCard.id(UInt32(PC_TOOL_SUNRAYS)) }
                        if shouldShowSecondaryTool(UInt32(PC_TOOL_DRAMATIC)) { dramaticCard.id(UInt32(PC_TOOL_DRAMATIC)) }
                        if shouldShowSecondaryTool(UInt32(PC_TOOL_MOOD)) { moodCard.id(UInt32(PC_TOOL_MOOD)) }
                        if shouldShowSecondaryTool(UInt32(PC_TOOL_TONING)) { toningCard.id(UInt32(PC_TOOL_TONING)) }
                        if shouldShowSecondaryTool(UInt32(PC_TOOL_MATTE)) { matteCard.id(UInt32(PC_TOOL_MATTE)) }
                        if shouldShowSecondaryTool(UInt32(PC_TOOL_GLOW)) { glowCard.id(UInt32(PC_TOOL_GLOW)) }
                        if shouldShowSecondaryTool(UInt32(PC_TOOL_GRAIN)) { grainCard.id(UInt32(PC_TOOL_GRAIN)) }
                        if shouldShowSecondaryTool(UInt32(PC_TOOL_ATMOSPHERE)) { atmosphereCard.id(UInt32(PC_TOOL_ATMOSPHERE)) }
                        if shouldShowSecondaryTool(UInt32(PC_TOOL_HIGH_KEY)) { highKeyCard.id(UInt32(PC_TOOL_HIGH_KEY)) }
                        if shouldShowSecondaryTool(UInt32(PC_TOOL_RELIGHT)) { relightCard.id(UInt32(PC_TOOL_RELIGHT)) }
                        if shouldShowSecondaryTool(UInt32(PC_TOOL_SUPERCONTRAST)) { supercontrastCard.id(UInt32(PC_TOOL_SUPERCONTRAST)) }
                        if shouldShowSecondaryTool(UInt32(PC_TOOL_COLOR_HARMONY)) { colorHarmonyCard.id(UInt32(PC_TOOL_COLOR_HARMONY)) }
                        if shouldShowSecondaryTool(UInt32(PC_TOOL_DODGE_BURN)) { dodgeBurnCard.id(UInt32(PC_TOOL_DODGE_BURN)) }
                    }

                    // Action bar placed at bottom of scrollable list (not pinned)
                    PCHairline()
                        .padding(.top, 6)

                    HStack(spacing: 6) {
                        Button { state.copyAdjustments() } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 11))
                                .foregroundColor(PCTheme.textSecondary)
                                .frame(width: 34, height: 28)
                                .background(PCTheme.elevatedBg)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                        .pointingHand()
                        .help("Copy Style (⌘C)")
                        .shortcutHint("⌘C", alignment: .top, x: 0, y: -8)

                        Button { state.pasteAdjustments(toSelectedInCatalog: true) } label: {
                            Image(systemName: "doc.on.clipboard")
                                .font(.system(size: 11))
                                .foregroundColor(state.clipboardParams == nil ? PCTheme.textMuted : PCTheme.textSecondary)
                                .frame(width: 34, height: 28)
                                .background(PCTheme.elevatedBg)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                        .pointingHand(state.clipboardParams != nil)
                        .disabled(state.clipboardParams == nil)
                        .help("Paste Style (⌘V)")
                        .shortcutHint("⌘V", alignment: .top, x: 0, y: -8)

                        Button { state.resetAllEdits() } label: {
                            Text("Reset")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(modifiedCount > 0 ? PCTheme.textPrimary : PCTheme.textMuted)
                                .frame(maxWidth: .infinity)
                                .frame(height: 28)
                                .background(PCTheme.elevatedBg)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                        .pointingHand(modifiedCount > 0)
                        .disabled(modifiedCount == 0)
                        .shortcutHint("⇧⌘R", alignment: .top, x: 0, y: -8)

                        Button { state.showSavePresetSheet = true } label: {
                            Text("Save Preset")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(PCTheme.accentForeground)
                                .frame(maxWidth: .infinity)
                                .frame(height: 28)
                                .background(PCTheme.accentWarm)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                        .pointingHand()
                    }
                    .padding(.top, 4)
                    .padding(.bottom, 6)
                }
                .padding(10)
            }
            .pcScrollHaptics(axis: .vertical, step: 110)
            .onChange(of: state.requestedExpandTool) { _, flag in
                guard let flag else { return }
                panelTab = .tools
                if flag == UInt32(PC_TOOL_AI_RETOUCH) {
                    isPresetsExpanded = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            proxy.scrollTo("presets_section_top", anchor: .top)
                        }
                        state.requestedExpandTool = nil
                    }
                    return
                }
                expandedTools.insert(flag)
                if moreFlags.contains(flag) {
                    showMoreTools = true
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        proxy.scrollTo(flag, anchor: .top)
                    }
                    state.requestedExpandTool = nil
                }
            }
            }
        }
        .background(PCTheme.panelBg)
    }

    // MARK: - Photo Info Popover

    private var photoInfoPopoverContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let photo = state.activePhoto {
                Text(photo.filename)
                    .font(.system(size: 12.5, weight: .bold))
                    .lineLimit(1)
                if photo.iso > 0 || photo.aperture > 0 || photo.exposureTime > 0 {
                    Text("\(photo.formattedFocal) · \(photo.formattedAperture) · \(photo.formattedShutter) · ISO \(photo.iso)")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundColor(PCTheme.textSecondary)
                }
                PCHairline()
                HStack { Text("Format").foregroundColor(PCTheme.textMuted); Spacer(); Text("\(photo.formatName)\(photo.isRaw ? " (RAW)" : "")") }
                if photo.width > 0 {
                    HStack { Text("Dimensions").foregroundColor(PCTheme.textMuted); Spacer(); Text("\(photo.width) × \(photo.height)") }
                }
                HStack { Text("Size").foregroundColor(PCTheme.textMuted); Spacer(); Text(photo.formattedFileSize) }
                if !photo.dateTaken.isEmpty {
                    HStack { Text("Date").foregroundColor(PCTheme.textMuted); Spacer(); Text(photo.dateTaken) }
                }
                if !photo.cameraModel.isEmpty {
                    HStack { Text("Camera").foregroundColor(PCTheme.textMuted); Spacer(); Text("\(photo.cameraMake) \(photo.cameraModel)".trimmingCharacters(in: .whitespaces)) }
                }
                if !photo.lensModel.isEmpty {
                    HStack { Text("Lens").foregroundColor(PCTheme.textMuted); Spacer(); Text(photo.lensModel) }
                }
                if !photo.locationLabel.isEmpty {
                    HStack { Text("Location").foregroundColor(PCTheme.textMuted); Spacer(); Text(photo.locationLabel) }
                }
            } else {
                Text("No photo selected").foregroundColor(PCTheme.textMuted)
            }
        }
        .font(.system(size: 11))
        .padding(14)
        .frame(width: 268)
    }

    // MARK: - Snapshots Popover

    private var snapshotsPopoverContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "bookmark.fill")
                    .font(.system(size: 11.5))
                    .foregroundColor(PCTheme.accentWarm)
                Text("Snapshots")
                    .font(.system(size: 13, weight: .bold))
                Spacer()
                Text("\(state.snapshots.count)")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundColor(PCTheme.textMuted)
            }

            HStack(spacing: 6) {
                TextField("Look name (optional)", text: $newSnapshotName)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11.5))
                    .onSubmit {
                        state.createSnapshot(name: newSnapshotName)
                        newSnapshotName = ""
                    }
                Button("Save") {
                    state.createSnapshot(name: newSnapshotName)
                    newSnapshotName = ""
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(state.activePhoto == nil)
            }

            PCHairline()

            if state.snapshots.isEmpty {
                Text("No snapshots")
                    .font(.system(size: 11))
                    .foregroundColor(PCTheme.textMuted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            } else {
                ScrollView {
                    VStack(spacing: 5) {
                        ForEach(state.snapshots) { snap in
                            HStack(spacing: 8) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .font(.system(size: 11))
                                    .foregroundColor(PCTheme.accentWarm)
                                Text(snap.name)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundColor(PCTheme.textPrimary)
                                    .lineLimit(1)
                                Spacer()
                                Button {
                                    state.deleteSnapshot(snap)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 10.5))
                                        .foregroundColor(PCTheme.textMuted)
                                }
                                .accessibilityLabel("Delete snapshot \(snap.name)")
                                .buttonStyle(.plain)
                                .pointingHand()
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(PCTheme.cardBg)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                            .onTapGesture {
                                PCHaptics.tap()
                                state.applySnapshot(snap)
                                showSnapshotsPopover = false
                            }
                        }
                    }
                }
                .frame(maxHeight: 200)
            }
        }
        .padding(12)
        .frame(width: 260)
        .background(PCTheme.panelBg)
    }

    // MARK: - Helpers

    private func sectionLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .bold))
            .tracking(0.9)
            .foregroundColor(PCTheme.textMuted)
            .padding(.horizontal, 4)
            .padding(.top, 2)
    }

    private func subGroup<C: View>(_ title: String, isOpen: Binding<Bool>, @ViewBuilder content: @escaping () -> C) -> some View {
        SubGroupSection(title: title, isOpen: isOpen, content: content)
    }

    private var aiRetouchCard: some View {
        toolCard(UInt32(PC_TOOL_AI_RETOUCH), icon: "wand.and.stars", title: "AI Retouch") {
            RSFNetStyleStrip()
        }
    }

    private func slider(_ label: String,
                        _ keyPath: WritableKeyPath<pc_edit_params_t, Float>,
                        range: ClosedRange<Double>,
                        defaultValue: Double = 0,
                        precision: Int = 0,
                        suffix: String = "",
                        accentColor: Color = PCTheme.accentWarm,
                        trackGradient: LinearGradient? = nil) -> some View {
        StudioSlider(
            label: label,
            value: Binding(
                get: { Double(state.editParams[keyPath: keyPath]) },
                set: { val in state.updateParams { $0[keyPath: keyPath] = Float(val) } }
            ),
            range: range,
            defaultValue: defaultValue,
            precision: precision,
            suffix: suffix,
            accentColor: accentColor,
            trackGradient: trackGradient,
            onCommit: { state.commitUndoSnapshot() }
        )
    }

    private func toolCard<C: View>(_ flag: UInt32, icon: String, title: String, @ViewBuilder content: @escaping () -> C) -> some View {
        ToolCard(
            icon: icon,
            title: title,
            isModified: state.editParams.isToolModified(flag),
            isEnabled: state.editParams.isToolEnabled(flag),
            isExpanded: expandedBinding(flag),
            onToggleEnabled: { state.updateParams({ $0.toggleTool(flag) }, commit: true) },
            onReset: { state.updateParams({ $0.resetTool(flag) }, commit: true) },
            content: content
        )
    }

    // MARK: - 1. ESSENTIALS (9 tools)

    private var developCard: some View {
        let isRaw = state.activePhoto?.isRaw ?? false
        return toolCard(UInt32(PC_TOOL_DEVELOP), icon: "sun.max", title: isRaw ? "Develop RAW" : "Develop") {
            // Light
            self.slider("Exposure", \.exposure, range: -5...5, precision: 2, suffix: " EV")
            self.slider("Smart Contrast", \.contrast, range: -100...100)
            self.slider("Highlights", \.highlights, range: -100...100)
            self.slider("Shadows", \.shadows, range: -100...100)
            self.slider("Smart HDR Fusion", \.hdr_fusion, range: 0...100)
            Divider().background(PCTheme.borderSubtle)
            // Blacks & Whites
            self.slider("Whites", \.whites, range: -100...100)
            self.slider("Blacks", \.blacks, range: -100...100)
            Divider().background(PCTheme.borderSubtle)
            // Color
            HStack(spacing: 6) {
                Button {
                    state.isPickingWB.toggle()
                    if state.isPickingWB {
                        state.isCropToolExpanded = false
                        state.isPlacingVignetteCenter = false
                        state.isPlacingSunCenter = false
                        state.isDodgeBurnActive = false
                    }
                } label: {
                    Label(state.isPickingWB ? "Picking WB..." : "Eyedropper (⌥W)", systemImage: "eyedropper")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(state.isPickingWB ? PCTheme.accentForeground : PCTheme.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4.5)
                        .background(state.isPickingWB ? PCTheme.accentWarm : PCTheme.elevatedBg)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .pointingHand()

                Button {
                    state.applyAutoWhiteBalance()
                } label: {
                    Label("Auto WB", systemImage: "wand.and.rays")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(PCTheme.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4.5)
                        .background(PCTheme.elevatedBg)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .pointingHand()
            }
            self.slider("Temperature", \.temperature, range: -100...100, trackGradient: PCTheme.tempGradient)
            self.slider("Tint", \.tint, range: -100...100, trackGradient: PCTheme.tintGradient)
            Divider().background(PCTheme.borderSubtle)

            subGroup("Curves", isOpen: $devCurvesOpen) {
                ToneCurveView(displayStore: state.displayStore)
            }
            Divider().background(PCTheme.borderSubtle)
            subGroup("Sharpness", isOpen: $devSharpOpen) {
                self.slider("Sharpen", \.dev_sharpen, range: 0...100)
                self.slider("Radius", \.dev_sharpen_radius, range: 0...100, defaultValue: 50)
                self.slider("Masking", \.dev_sharpen_masking, range: 0...100)
            }
            Divider().background(PCTheme.borderSubtle)
            subGroup("Noise Reduction", isOpen: $devNoiseOpen) {
                self.slider("Luminosity", \.dev_denoise_luma, range: 0...100)
                self.slider("Color", \.dev_denoise_color, range: 0...100)
                self.slider("Boost", \.dev_denoise_boost, range: 0...100)
            }
            Divider().background(PCTheme.borderSubtle)
            subGroup("Optics", isOpen: $devOpticsOpen) {
                Toggle("Auto Lens Profile", isOn: Binding(
                    get: { state.editParams.optics_auto_profile != 0 },
                    set: { on in
                        PCHaptics.tap()
                        state.toggleAutoLensProfile(on)
                    }
                ))
                .font(.system(size: 11))
                .toggleStyle(.switch)
                .controlSize(.mini)
                if !cString(state.editParams.optics_profile_name).isEmpty {
                    Text(cString(state.editParams.optics_profile_name))
                        .font(.system(size: 10))
                        .foregroundColor(PCTheme.textMuted)
                }
                self.slider("Distortion", \.optics_distortion, range: -100...100)
                self.slider("Devignette", \.optics_devignette, range: 0...100)
                self.slider("Fix Vignette Midpoint", \.optics_vignette_midpoint, range: 0...100, defaultValue: 50)
                self.slider("Chromatic Aberration", \.optics_ca, range: 0...100)
            }
            Divider().background(PCTheme.borderSubtle)
            subGroup("Transform", isOpen: $devTransformOpen) {
                self.slider("Vertical", \.transform_vertical, range: -100...100)
                self.slider("Horizontal", \.transform_horizontal, range: -100...100)
                self.slider("Aspect", \.transform_aspect, range: -100...100)
            }
        }
    }

    private var cropCard: some View {
        toolCard(UInt32(PC_TOOL_CROP), icon: "crop.rotate", title: "Crop") {
            HStack(spacing: 4) {
                ForEach([("Free", 0.0), ("1:1", 1.0), ("4:3", 4.0/3.0), ("3:2", 1.5), ("16:9", 16.0/9.0)], id: \.0) { label, ratio in
                    Button(label) { applyAspectCrop(ratio) }
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(PCTheme.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .background(PCTheme.elevatedBg)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .buttonStyle(.plain)
                        .pointingHand()
                }
            }
            self.slider("Straighten", \.straighten, range: -45...45, precision: 1, suffix: "°")
            HStack(spacing: 6) {
                Button { state.updateParams({ $0.rotate_steps = ($0.rotate_steps + 3) & 3 }, commit: true) } label: {
                    Label("90° L", systemImage: "rotate.left")
                        .font(.system(size: 10.5)).frame(maxWidth: .infinity).padding(.vertical, 5)
                        .background(PCTheme.elevatedBg).clipShape(RoundedRectangle(cornerRadius: 5))
                }.buttonStyle(.plain).pointingHand()
                Button { state.updateParams({ $0.rotate_steps = ($0.rotate_steps + 1) & 3 }, commit: true) } label: {
                    Label("90° R", systemImage: "rotate.right")
                        .font(.system(size: 10.5)).frame(maxWidth: .infinity).padding(.vertical, 5)
                        .background(PCTheme.elevatedBg).clipShape(RoundedRectangle(cornerRadius: 5))
                }.buttonStyle(.plain).pointingHand()
                Button { state.updateParams({ $0.flip_h = $0.flip_h == 0 ? 1 : 0 }, commit: true) } label: {
                    Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                        .frame(maxWidth: .infinity).padding(.vertical, 5)
                        .background(state.editParams.flip_h != 0 ? PCTheme.accentWarm.opacity(0.3) : PCTheme.elevatedBg)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                }.buttonStyle(.plain).pointingHand()
                .accessibilityLabel("Flip horizontally")
                .help("Flip horizontally")
                Button { state.updateParams({ $0.flip_v = $0.flip_v == 0 ? 1 : 0 }, commit: true) } label: {
                    Image(systemName: "arrow.up.and.down.righttriangle.up.righttriangle.down")
                        .frame(maxWidth: .infinity).padding(.vertical, 5)
                        .background(state.editParams.flip_v != 0 ? PCTheme.accentWarm.opacity(0.3) : PCTheme.elevatedBg)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                }.buttonStyle(.plain).pointingHand()
                .accessibilityLabel("Flip vertically")
                .help("Flip vertically")
            }
            Button("Apply Crop") {
                state.isCropToolExpanded = false
                expandedTools.remove(UInt32(PC_TOOL_CROP))
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(PCTheme.accentForeground)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background(PCTheme.accentWarm)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .buttonStyle(.plain)
            .pointingHand()
        }
    }

    private func applyAspectCrop(_ targetRatio: Double) {
        if targetRatio == 0 {
            state.updateParams({ $0.crop_x = 0; $0.crop_y = 0; $0.crop_w = 1; $0.crop_h = 1 }, commit: true)
            return
        }
        guard let img = state.originalImage else { return }
        let srcRatio = Double(img.width) / max(1, Double(img.height))
        var cw = 1.0, ch = 1.0
        if srcRatio > targetRatio { cw = targetRatio / srcRatio } else { ch = srcRatio / targetRatio }
        let cx = (1.0 - cw) / 2.0, cy = (1.0 - ch) / 2.0
        state.updateParams({ $0.crop_x = Float(cx); $0.crop_y = Float(cy); $0.crop_w = Float(cw); $0.crop_h = Float(ch) }, commit: true)
    }

    private var structureCard: some View {
        toolCard(UInt32(PC_TOOL_STRUCTURE), icon: "cube.transparent", title: "Structure") {
            self.slider("Amount", \.structure_amount, range: -100...100)
            self.slider("Boost", \.structure_boost, range: 0...100)
        }
    }

    private var colorCard: some View {
        toolCard(UInt32(PC_TOOL_COLOR), icon: "paintpalette", title: "Color") {
            self.slider("Saturation", \.saturation, range: -100...100)
            self.slider("Vibrance", \.vibrance, range: -100...100)
            self.slider("Remove Color Cast", \.remove_color_cast, range: 0...100)
            Divider().background(PCTheme.borderSubtle)
            Text("HSL").font(.system(size: 10.5, weight: .semibold)).foregroundColor(PCTheme.textSecondary)
            Picker("", selection: $hslMode) {
                Text("Hue").tag(0)
                Text("Saturation").tag(1)
                Text("Luminance").tag(2)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)

            ForEach(0..<8, id: \.self) { i in
                StudioSlider(
                    label: colorBands[i].0,
                    value: Binding(
                        get: {
                            switch hslMode {
                            case 0: return Double(getTuple8(state.editParams.hsl_hue, i))
                            case 1: return Double(getTuple8(state.editParams.hsl_sat, i))
                            default: return Double(getTuple8(state.editParams.hsl_lum, i))
                            }
                        },
                        set: { v in
                            state.updateParams { p in
                                switch hslMode {
                                case 0: setTuple8(&p.hsl_hue, i, Float(v))
                                case 1: setTuple8(&p.hsl_sat, i, Float(v))
                                default: setTuple8(&p.hsl_lum, i, Float(v))
                                }
                            }
                        }
                    ),
                    range: -100...100,
                    accentColor: colorBands[i].1,
                    onCommit: { state.commitUndoSnapshot() }
                )
            }
            Divider().background(PCTheme.borderSubtle)
            PointColorSectionView()
        }
    }

    private var bwCard: some View {
        toolCard(UInt32(PC_TOOL_BW), icon: "circle.lefthalf.filled", title: "Black & White") {
            Toggle("Convert to B&W", isOn: Binding(
                get: { state.editParams.bw_enabled != 0 },
                set: { on in
                    PCHaptics.tap()
                    state.updateParams({ $0.bw_enabled = on ? 1 : 0 }, commit: true)
                }
            ))
            .font(.system(size: 11.5))
            .toggleStyle(.switch)
            .controlSize(.mini)

            Picker("", selection: $bwMode) {
                Text("Luminance").tag(0)
                Text("Saturation").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)

            ForEach(0..<8, id: \.self) { i in
                StudioSlider(
                    label: colorBands[i].0,
                    value: Binding(
                        get: {
                            bwMode == 0
                                ? Double(getTuple8(state.editParams.bw_lum, i))
                                : Double(getTuple8(state.editParams.bw_sat, i))
                        },
                        set: { v in
                            state.updateParams { p in
                                if bwMode == 0 { setTuple8(&p.bw_lum, i, Float(v)) }
                                else { setTuple8(&p.bw_sat, i, Float(v)) }
                            }
                        }
                    ),
                    range: bwMode == 0 ? -100...100 : 0...100,
                    accentColor: colorBands[i].1,
                    onCommit: { state.commitUndoSnapshot() }
                )
            }
        }
    }

    private var detailsCard: some View {
        toolCard(UInt32(PC_TOOL_DETAILS), icon: "scope", title: "Details") {
            self.slider("Small Details", \.details_small, range: -100...100)
            self.slider("Medium Details", \.details_medium, range: -100...100)
            self.slider("Large Details", \.details_large, range: -100...100)
            self.slider("Details Masking", \.details_masking, range: 0...100)
            Divider().background(PCTheme.borderSubtle)
            self.slider("Sharpening", \.sharpen_amount, range: 0...100)
            self.slider("Radius", \.sharpen_radius, range: 0...100, defaultValue: 50)
            self.slider("Masking", \.sharpen_masking, range: 0...100)
        }
    }

    private var denoiseCard: some View {
        toolCard(UInt32(PC_TOOL_DENOISE), icon: "aqi.medium", title: "Denoise") {
            self.slider("Luminosity Denoise", \.denoise_luma, range: 0...100)
            self.slider("Color Denoise", \.denoise_color, range: 0...100)
            self.slider("Boost", \.denoise_boost, range: 0...100)
            if pc_ai_has_denoise_model() != 0 {
                Divider().background(PCTheme.borderSubtle)
                StudioSlider(
                    label: "AI Denoise (SCUNet)",
                    value: Binding(
                        get: { Double(state.editParams.ai_denoise_amount) },
                        set: { v in
                            state.updateParams({ p in
                                p.ai_denoise_amount = Float(v)
                                p.enabled_tools |= UInt32(PC_TOOL_AI_DENOISE)
                            }, commit: false)
                        }
                    ),
                    range: 0...100,
                    onCommit: { state.commitUndoSnapshot() }
                )
            }
        }
    }

    private var landscapeCard: some View {
        toolCard(UInt32(PC_TOOL_LANDSCAPE), icon: "mountain.2", title: "Landscape") {
            self.slider("Dehaze", \.dehaze, range: 0...100)
            self.slider("Golden Hour", \.golden_hour, range: 0...100)
            self.slider("Foliage Enhancer", \.foliage_enhancer, range: 0...100)
            self.slider("Foliage Hue", \.foliage_hue, range: -100...100)
        }
    }

    private var vignetteCard: some View {
        toolCard(UInt32(PC_TOOL_VIGNETTE), icon: "viewfinder.circle", title: "Vignette") {
            Button {
                state.isPlacingVignetteCenter.toggle()
                if state.isPlacingVignetteCenter {
                    state.isPlacingSunCenter = false
                    state.isDodgeBurnActive = false
                    state.isCropToolExpanded = false
                }
            } label: {
                Label(state.isPlacingVignetteCenter ? "Done Choosing Subject" : "Choose Subject", systemImage: "scope")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(state.isPlacingVignetteCenter ? PCTheme.accentForeground : PCTheme.textPrimary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(state.isPlacingVignetteCenter ? PCTheme.accentWarm : PCTheme.elevatedBg)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .pointingHand()

            self.slider("Amount", \.vignette_amount, range: -100...100)
            self.slider("Size", \.vignette_size, range: 0...100, defaultValue: 50)
            self.slider("Roundness", \.vignette_roundness, range: -100...100)
            self.slider("Feather", \.vignette_feather, range: 0...100, defaultValue: 50)
            self.slider("Inner Light", \.vignette_inner_light, range: 0...100)
        }
    }

    // MARK: - 2. CREATIVE (9 tools)

    private var sunraysCard: some View {
        toolCard(UInt32(PC_TOOL_SUNRAYS), icon: "sun.and.horizon", title: "Sunrays") {
            Button {
                state.isPlacingSunCenter.toggle()
                if state.isPlacingSunCenter {
                    state.isPlacingVignetteCenter = false
                    state.isDodgeBurnActive = false
                    state.isCropToolExpanded = false
                }
            } label: {
                Label(state.isPlacingSunCenter ? "Done Placing Sun" : "Place Sun Center", systemImage: "sun.max.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(state.isPlacingSunCenter ? PCTheme.accentForeground : PCTheme.textPrimary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(state.isPlacingSunCenter ? PCTheme.accentWarm : PCTheme.elevatedBg)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .pointingHand()

            self.slider("Amount", \.sun_amount, range: 0...100)
            self.slider("Overall Look", \.sun_look, range: 0...100, defaultValue: 50)
            self.slider("Sunrays Length", \.sun_length, range: 0...100, defaultValue: 50)
            self.slider("Penetration", \.sun_penetration, range: 0...100, defaultValue: 50)
            Divider().background(PCTheme.borderSubtle)
            self.slider("Sun Radius", \.sun_radius, range: 0...100, defaultValue: 35)
            self.slider("Sun Glow Radius", \.sun_glow_radius, range: 0...100, defaultValue: 45)
            self.slider("Sun Glow Amount", \.sun_glow_amount, range: 0...100, defaultValue: 50)
            self.slider("Number of Sunrays", \.sun_rays_number, range: 0...100, defaultValue: 45)
            self.slider("Randomize", \.sun_randomize, range: 0...100)
            self.slider("Sun Warmth", \.sun_warmth, range: 0...100, defaultValue: 50)
            self.slider("Sunrays Warmth", \.sun_rays_warmth, range: 0...100, defaultValue: 50)
        }
    }

    private var dramaticCard: some View {
        toolCard(UInt32(PC_TOOL_DRAMATIC), icon: "bolt.circle", title: "Dramatic") {
            self.slider("Amount", \.dramatic_amount, range: 0...100)
            self.slider("Local Contrast", \.dramatic_local_contrast, range: 0...100, defaultValue: 35)
            self.slider("Brightness", \.dramatic_brightness, range: -100...100)
            self.slider("Saturation", \.dramatic_saturation, range: -100...100)
        }
    }

    private var moodCard: some View {
        toolCard(UInt32(PC_TOOL_MOOD), icon: "film", title: "Mood") {
            Picker("Choose LUT", selection: Binding(
                get: { Int(state.editParams.lut_builtin_id) },
                set: { id in
                    state.updateParams({ p in
                        p.lut_builtin_id = Int32(id)
                        writeCString("", to: &p.lut_path)
                        if id > 0 && p.lut_amount < 1 { p.lut_amount = 55 }
                    }, commit: true)
                }
            )) {
                Text("None").tag(Int(PC_LUT_NONE))
                Text("Teal & Orange").tag(Int(PC_LUT_TEAL_ORANGE))
                Text("Warm Film").tag(Int(PC_LUT_WARM_FILM))
                Text("Nordic Cool").tag(Int(PC_LUT_NORDIC_COOL))
                Text("Moody Forest").tag(Int(PC_LUT_MOODY_FOREST))
                Text("Golden Sunset").tag(Int(PC_LUT_GOLDEN_SUNSET))
                Text("Matte Noir").tag(Int(PC_LUT_MATTE_NOIR))
            }
            .font(.system(size: 11))

            HStack {
                let customPath = cString(state.editParams.lut_path)
                if !customPath.isEmpty {
                    Text((customPath as NSString).lastPathComponent)
                        .font(.system(size: 10))
                        .foregroundColor(PCTheme.accentWarm)
                        .lineLimit(1)
                }
                Spacer()
                Button("Load Custom LUT (.cube)...") { state.importCubeLUT() }
                    .font(.system(size: 10.5))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }

            self.slider("Amount", \.lut_amount, range: 0...100)
            self.slider("Contrast", \.lut_contrast, range: -100...100)
            self.slider("Saturation", \.lut_saturation, range: -100...100)
        }
    }

    private var toningCard: some View {
        toolCard(UInt32(PC_TOOL_TONING), icon: "circle.hexagongrid", title: "Toning") {
            self.slider("Amount", \.toning_amount, range: 0...100, defaultValue: 100)
            Divider().background(PCTheme.borderSubtle)
            Text("Highlights").font(.system(size: 10.5, weight: .semibold)).foregroundColor(PCTheme.textSecondary)
            self.slider("Saturation", \.toning_highlights_sat, range: 0...100)
            self.slider("Hue", \.toning_highlights_hue, range: 0...360, suffix: "°", trackGradient: PCTheme.hueSpectrum)
            PCHairline()
            Text("Shadows").font(.system(size: 10.5, weight: .semibold)).foregroundColor(PCTheme.textSecondary)
            self.slider("Saturation", \.toning_shadows_sat, range: 0...100)
            self.slider("Hue", \.toning_shadows_hue, range: 0...360, suffix: "°", trackGradient: PCTheme.hueSpectrum)
            Divider().background(PCTheme.borderSubtle)
            self.slider("Balance", \.toning_balance, range: -100...100)
        }
    }

    private var matteCard: some View {
        toolCard(UInt32(PC_TOOL_MATTE), icon: "square.fill.on.square.fill", title: "Matte") {
            self.slider("Amount", \.matte_amount, range: 0...100)
            self.slider("Fade", \.matte_fade, range: 0...100, defaultValue: 40)
            self.slider("Contrast", \.matte_contrast, range: -100...100)
            self.slider("Vividness", \.matte_vividness, range: 0...100, defaultValue: 50)
            Divider().background(PCTheme.borderSubtle)
            Text("Color Toning").font(.system(size: 10.5, weight: .semibold)).foregroundColor(PCTheme.textSecondary)
            self.slider("Range", \.matte_tone_range, range: 0...100, defaultValue: 50)
            self.slider("Hue", \.matte_tone_hue, range: 0...360, suffix: "°", trackGradient: PCTheme.hueSpectrum)
            self.slider("Saturation", \.matte_tone_sat, range: 0...100)
        }
    }

    private var glowCard: some View {
        toolCard(UInt32(PC_TOOL_GLOW), icon: "sparkle", title: "Glow") {
            Picker("Type", selection: Binding(
                get: { Int(state.editParams.glow_type) },
                set: { t in state.updateParams({ $0.glow_type = Int32(t) }, commit: true) }
            )) {
                Text("Soft Focus").tag(Int(PC_GLOW_SOFT_FOCUS))
                Text("Glow").tag(Int(PC_GLOW_GLOW))
                Text("Orton Effect").tag(Int(PC_GLOW_ORTON))
                Text("Orton Effect Soft").tag(Int(PC_GLOW_ORTON_SOFT))
            }
            .font(.system(size: 11))
            self.slider("Amount", \.glow_amount, range: 0...100)
            self.slider("Softness", \.glow_softness, range: 0...100, defaultValue: 50)
            self.slider("Brightness", \.glow_brightness, range: -100...100)
            self.slider("Contrast", \.glow_contrast, range: -100...100)
            self.slider("Warmth", \.glow_warmth, range: -100...100)
        }
    }

    private var grainCard: some View {
        toolCard(UInt32(PC_TOOL_GRAIN), icon: "circle.grid.3x3.fill", title: "Film Grain") {
            self.slider("Amount", \.grain_amount, range: 0...100)
            self.slider("Size", \.grain_size, range: 0...100, defaultValue: 25)
            self.slider("Roughness", \.grain_roughness, range: 0...100, defaultValue: 50)
        }
    }

    private var atmosphereCard: some View {
        toolCard(UInt32(PC_TOOL_ATMOSPHERE), icon: "cloud.fog", title: "Atmosphere") {
            Picker("Mode", selection: Binding(
                get: { Int(state.editParams.atmosphere_mode) },
                set: { m in state.updateParams({ $0.atmosphere_mode = Int32(m) }, commit: true) }
            )) {
                Text("Fog").tag(Int(PC_ATMO_FOG))
                Text("Layered Fog").tag(Int(PC_ATMO_LAYERED_FOG))
                Text("Mist").tag(Int(PC_ATMO_MIST))
                Text("Haze").tag(Int(PC_ATMO_HAZE))
            }
            .font(.system(size: 11))
            self.slider("Amount", \.atmosphere_amount, range: 0...100)
            self.slider("Depth", \.atmosphere_depth, range: 0...100, defaultValue: 50)
            self.slider("Lightness", \.atmosphere_lightness, range: 0...100, defaultValue: 60)
        }
    }

    // MARK: - 3. PORTRAIT (3 tools)

    private var portraitRetouchCard: some View {
        toolCard(UInt32(PC_TOOL_PORTRAIT), icon: "face.smiling", title: "Portrait Retouch") {
            HStack(spacing: 6) {
                Toggle("Annotations", isOn: Binding(
                    get: { state.showPortraitAnnotations },
                    set: { on in
                        PCHaptics.tap()
                        state.showPortraitAnnotations = on
                    }
                ))
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
                    .foregroundColor(PCTheme.textSecondary)
                Spacer()
                if state.editParams.heal_spot_count > 0 {
                    Button("Clear Spots (\(state.editParams.heal_spot_count))") {
                        state.clearPortraitHealSpots()
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(PCTheme.rejectRed)
                    .buttonStyle(.plain)
                    .pointingHand()
                }
            }
            self.slider("Blemishes", \.portrait_blemish_amount, range: 0...100, defaultValue: 100)
            self.slider("Even Skin", \.portrait_skin_smooth, range: 0...100)
            self.slider("Eye Clarity", \.portrait_eye_enhance, range: 0...100)
            self.slider("Under-Eye", \.portrait_undereye, range: 0...100)
            self.slider("Face Light", \.portrait_face_light, range: 0...100)
        }
    }

    private var highKeyCard: some View {
        toolCard(UInt32(PC_TOOL_HIGH_KEY), icon: "sun.min", title: "High Key") {
            self.slider("Amount", \.highkey_amount, range: 0...100)
            self.slider("Standard High Key", \.highkey_standard, range: 0...100, defaultValue: 50)
            self.slider("Dynamic High Key", \.highkey_dynamic, range: 0...100)
            self.slider("Blacks", \.highkey_blacks, range: -100...100)
            self.slider("Glow", \.highkey_glow, range: 0...100)
            self.slider("Saturation", \.highkey_saturation, range: -100...100)
            self.slider("Contrast", \.highkey_contrast, range: -100...100)
        }
    }

    private var relightCard: some View {
        toolCard(UInt32(PC_TOOL_RELIGHT), icon: "light.max", title: "Relight") {
            self.slider("Brightness Near", \.relight_near, range: -100...100)
            self.slider("Brightness Far", \.relight_far, range: -100...100)
            self.slider("Depth", \.relight_depth, range: 0...100, defaultValue: 50)
            self.slider("Dehalo", \.relight_dehalo, range: 0...100, defaultValue: 30)
            self.slider("Warmth Near", \.relight_warmth_near, range: -100...100)
            self.slider("Warmth Far", \.relight_warmth_far, range: -100...100)
        }
    }

    // MARK: - 4. PROFESSIONAL (3 tools)

    private var supercontrastCard: some View {
        toolCard(UInt32(PC_TOOL_SUPERCONTRAST), icon: "circle.grid.cross", title: "Supercontrast") {
            self.slider("Highlights Contrast", \.sc_highlights, range: 0...100)
            self.slider("Highlights Balance", \.sc_highlights_balance, range: -100...100)
            Divider().background(PCTheme.borderSubtle)
            self.slider("Midtones Contrast", \.sc_midtones, range: 0...100)
            self.slider("Midtones Balance", \.sc_midtones_balance, range: -100...100)
            Divider().background(PCTheme.borderSubtle)
            self.slider("Shadows Contrast", \.sc_shadows, range: 0...100)
            self.slider("Shadows Balance", \.sc_shadows_balance, range: -100...100)
        }
    }

    private var colorHarmonyCard: some View {
        toolCard(UInt32(PC_TOOL_COLOR_HARMONY), icon: "paintpalette.fill", title: "Color Harmony") {
            self.slider("Brilliance", \.ch_brilliance, range: 0...100)
            self.slider("Warmth", \.ch_warmth, range: -100...100)
            Divider().background(PCTheme.borderSubtle)
            Text("Color Contrast").font(.system(size: 10.5, weight: .semibold)).foregroundColor(PCTheme.textSecondary)
            self.slider("Amount", \.ch_contrast_amount, range: 0...100)
            self.slider("Hue", \.ch_contrast_hue, range: 0...360, suffix: "°", trackGradient: PCTheme.hueSpectrum)
            Divider().background(PCTheme.borderSubtle)
            Text("Split Color Warmth").font(.system(size: 10.5, weight: .semibold)).foregroundColor(PCTheme.textSecondary)
            self.slider("Warm", \.ch_split_warm, range: -100...100, accentColor: .orange)
            self.slider("Cool", \.ch_split_cool, range: -100...100, accentColor: PCTheme.accentBlue)
            Divider().background(PCTheme.borderSubtle)
            Text("Color Balance").font(.system(size: 10.5, weight: .semibold)).foregroundColor(PCTheme.textSecondary)
            Picker("", selection: $colorBalRange) {
                Text("Shadows").tag(0)
                Text("Midtones").tag(1)
                Text("Highlights").tag(2)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)

            ForEach([(0, "Cyan — Red", PCTheme.cyanRedGradient), (1, "Magenta — Green", PCTheme.magentaGreenGradient), (2, "Yellow — Blue", PCTheme.yellowBlueGradient)], id: \.0) { ch, label, grad in
                StudioSlider(
                    label: label,
                    value: Binding(
                        get: {
                            switch colorBalRange {
                            case 0: return Double(getTuple3(state.editParams.ch_bal_sh, ch))
                            case 2: return Double(getTuple3(state.editParams.ch_bal_hi, ch))
                            default: return Double(getTuple3(state.editParams.ch_bal_mid, ch))
                            }
                        },
                        set: { v in
                            state.updateParams { p in
                                switch colorBalRange {
                                case 0: setTuple3(&p.ch_bal_sh, ch, Float(v))
                                case 2: setTuple3(&p.ch_bal_hi, ch, Float(v))
                                default: setTuple3(&p.ch_bal_mid, ch, Float(v))
                                }
                            }
                        }
                    ),
                    range: -100...100,
                    trackGradient: grad,
                    onCommit: { state.commitUndoSnapshot() }
                )
            }
        }
    }

    private var dodgeBurnCard: some View {
        toolCard(UInt32(PC_TOOL_DODGE_BURN), icon: "paintbrush.pointed", title: "Dodge & Burn") {
            Button {
                state.isDodgeBurnActive.toggle()
                if state.isDodgeBurnActive {
                    state.isPlacingVignetteCenter = false
                    state.isPlacingSunCenter = false
                    state.isCropToolExpanded = false
                }
            } label: {
                Label(state.isDodgeBurnActive ? "Done Painting" : "Paint on Photo", systemImage: "paintbrush.pointed.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(state.isDodgeBurnActive ? PCTheme.accentForeground : PCTheme.textPrimary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(state.isDodgeBurnActive ? PCTheme.accentWarm : PCTheme.elevatedBg)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .pointingHand()

            Picker("Mode", selection: $state.dodgeBurnMode) {
                Text("Lighten").tag(0)
                Text("Darken").tag(1)
                Text("Erase").tag(2)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)

            StudioSlider(label: "Size", value: $state.dodgeBurnBrushSize, range: 5...100, defaultValue: 28)
            StudioSlider(label: "Strength", value: $state.dodgeBurnStrength, range: 5...100, defaultValue: 35, suffix: "%")
            self.slider("Overall Amount", \.dodge_burn_amount, range: 0...100, defaultValue: 100, suffix: "%")

            HStack {
                Text("\(state.editParams.dodge_burn_count) / \(Int(PC_MAX_DB_STROKES)) strokes")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundColor(PCTheme.textMuted)
                Spacer()
                Button("Clear Strokes") {
                    state.updateParams({ $0.dodge_burn_count = 0 }, commit: true)
                }
                .font(.system(size: 10.5))
                .foregroundColor(PCTheme.rejectRed)
                .buttonStyle(.plain)
                .disabled(state.editParams.dodge_burn_count == 0)
            }
        }
    }
}

private struct SubGroupSection<Content: View>: View {
    let title: String
    @Binding var isOpen: Bool
    @ViewBuilder let content: () -> Content
    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                PCHaptics.tap()
                withAnimation(.easeInOut(duration: 0.14)) {
                    isOpen.toggle()
                }
            } label: {
                HStack {
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(isHovering || isOpen ? PCTheme.textPrimary : PCTheme.textSecondary)
                    Spacer()
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(isHovering ? PCTheme.textSecondary : PCTheme.textMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 5).fill(isHovering ? PCTheme.hoverBg : Color.clear))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHand()
            .onHover { isHovering = $0 }

            if isOpen {
                content()
            }
        }
    }
}
