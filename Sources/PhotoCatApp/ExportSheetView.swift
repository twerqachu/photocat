import AppKit
import CPhotoCatCore
import SwiftUI

struct ExportSheetView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    private var previewFilename: String {
        let base: String
        if let name = state.activePhoto?.filename {
            base = (name as NSString).deletingPathExtension
        } else {
            base = "photo"
        }
        return "\(base)\(state.exportSettings.suffix).\(state.exportSettings.fileExtension)"
    }

    private func scopeCount(_ scope: ExportScope) -> Int {
        switch scope {
        case .active: return state.activePhoto == nil ? 0 : 1
        case .selected: return state.selectedPhotoIDs.isEmpty ? (state.activePhoto == nil ? 0 : 1) : state.selectedPhotoIDs.count
        case .picks: return state.counts.picks
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(PCTheme.accentBlue)
                Text(scopeCount(state.exportScope) > 1
                     ? "Export \(scopeCount(state.exportScope)) Photos"
                     : "Export Photo")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(PCTheme.textPrimary)
                Spacer()
                if PhotoCatGPU.isAvailable {
                    HStack(spacing: 4) {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 10, weight: .bold))
                        Text("Metal GPU")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundColor(PCTheme.accentWarm)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(PCTheme.accentWarmSoft)
                    .clipShape(Capsule())
                    .help("Accelerated on \(PhotoCatGPU.deviceName)")
                }
            }

            // One-click delivery presets
            HStack(spacing: 6) {
                ForEach(ExportPreset.builtIns) { preset in
                    Button {
                        state.exportSettings.apply(preset)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                Image(systemName: preset.icon)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(PCTheme.accentWarm)
                                Text(preset.name)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundColor(PCTheme.textPrimary)
                            }
                            Text(preset.subtitle)
                                .font(.system(size: 10))
                                .foregroundColor(PCTheme.textMuted)
                                .lineLimit(2, reservesSpace: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(state.exportSettings.suffix == preset.suffix ? PCTheme.accentWarmSoft : PCTheme.cardBg)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(state.exportSettings.suffix == preset.suffix ? PCTheme.accentWarm.opacity(0.5) : PCTheme.borderSubtle, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            // Scope selector
            Picker("", selection: $state.exportScope) {
                ForEach(ExportScope.allCases) { s in
                    Text("\(s.rawValue) (\(scopeCount(s)))").tag(s)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            PCHairline()

            // Group 1: Format & Quality
            groupCard("FORMAT & QUALITY") {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                    GridRow {
                        fieldLabel("Format")
                        Picker("", selection: $state.exportSettings.format) {
                            Text("JPEG").tag(Int32(PC_EXPORT_JPEG))
                            Text("PNG").tag(Int32(PC_EXPORT_PNG))
                            Text("TIFF").tag(Int32(PC_EXPORT_TIFF))
                            Text("WebP").tag(Int32(PC_EXPORT_WEBP))
                            Text("HEIC HDR").tag(Int32(PC_EXPORT_HEIC_HDR))
                        }
                        .labelsHidden()
                        .frame(width: 210)
                    }

                    if state.exportSettings.format == Int32(PC_EXPORT_JPEG)
                        || state.exportSettings.format == Int32(PC_EXPORT_WEBP)
                        || state.exportSettings.format == Int32(PC_EXPORT_HEIC_HDR) {
                        GridRow {
                            fieldLabel("Quality")
                            HStack(spacing: 10) {
                                Slider(value: $state.exportSettings.quality, in: 10...100)
                                    .tint(PCTheme.accentWarm)
                                    .frame(width: 170)
                                Text("\(Int(state.exportSettings.quality))%")
                                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                    .foregroundColor(PCTheme.textPrimary)
                                    .frame(width: 36, alignment: .trailing)
                            }
                        }
                    } else {
                        GridRow {
                            fieldLabel("Bit Depth")
                            Picker("", selection: $state.exportSettings.bitDepth) {
                                Text("8-bit").tag(Int32(8))
                                Text("16-bit").tag(Int32(16))
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 210)
                        }
                    }
                }
            }

            // Group 2: Color & Dimensions
            groupCard("COLOR & DIMENSIONS") {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                    GridRow {
                        fieldLabel("Color Space")
                        Picker("", selection: $state.exportSettings.colorSpace) {
                            Text("sRGB").tag(Int32(PC_CS_SRGB))
                            Text("Display P3").tag(Int32(PC_CS_DISPLAY_P3))
                            Text("Adobe RGB").tag(Int32(PC_CS_ADOBE_RGB))
                        }
                        .labelsHidden()
                        .frame(width: 210)
                    }

                    GridRow {
                        fieldLabel("Resize")
                        HStack(spacing: 8) {
                            Picker("", selection: $state.exportSettings.resizeMode) {
                                Text("Original Size").tag(Int32(PC_RESIZE_NONE))
                                Text("Long Edge (px)").tag(Int32(PC_RESIZE_LONG_EDGE))
                                Text("Short Edge (px)").tag(Int32(PC_RESIZE_SHORT_EDGE))
                                Text("Scale (%)").tag(Int32(PC_RESIZE_SCALE_PCT))
                            }
                            .labelsHidden()
                            .frame(width: 142)
                            if state.exportSettings.resizeMode != Int32(PC_RESIZE_NONE) {
                                TextField("", value: $state.exportSettings.resizeValue, format: .number)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 68)
                            }
                        }
                    }

                    GridRow {
                        fieldLabel("AI Upscale")
                        Picker("", selection: $state.exportSettings.superResScale) {
                            Text("Off").tag(1)
                            Text("2×").tag(2)
                            Text("4×").tag(4)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 210)
                    }
                }
            }

            // Group 3: Destination & Filename
            groupCard("DESTINATION & FILENAME") {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                    GridRow {
                        fieldLabel("Suffix")
                        TextField("_photocat", text: $state.exportSettings.suffix)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 210)
                    }

                    GridRow {
                        fieldLabel("Preview")
                        Text(previewFilename)
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundColor(PCTheme.accentWarm)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    GridRow {
                        fieldLabel("Folder")
                        HStack(spacing: 8) {
                            Text(state.exportSettings.destinationFolder?.path ?? "Not selected")
                                .font(.system(size: 11))
                                .foregroundColor(state.exportSettings.destinationFolder == nil ? PCTheme.textMuted : PCTheme.textPrimary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: 205, alignment: .leading)
                            Button("Choose...") { chooseFolder() }
                                .controlSize(.small)
                        }
                    }
                }
            }

            HStack(spacing: 18) {
                Toggle("Include camera metadata", isOn: $state.exportSettings.includeMetadata)
                Toggle("Include location (GPS)", isOn: $state.exportSettings.includeLocation)
                    .disabled(!state.exportSettings.includeMetadata)
            }
            .toggleStyle(.checkbox)
            .font(.system(size: 11.5))
            .foregroundColor(PCTheme.textSecondary)

            Toggle("Reveal exported files in Finder", isOn: $state.exportSettings.openInFinder)
                .toggleStyle(.checkbox)
                .font(.system(size: 11.5))
                .foregroundColor(PCTheme.textSecondary)

            if state.isExporting {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Exporting \(state.exportCurrentIndex) / \(max(1, state.exportTotalCount))...")
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundColor(PCTheme.textSecondary)
                    ProgressView(value: state.exportProgress)
                        .tint(PCTheme.accentWarm)
                }
                .padding(.top, 2)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(state.isExporting)

                Button {
                    if state.exportSettings.destinationFolder == nil {
                        chooseFolder()
                    }
                    if state.exportSettings.destinationFolder != nil {
                        state.performExport(settings: state.exportSettings, scope: state.exportScope)
                    }
                } label: {
                    Text(state.isExporting ? "Exporting..." : "Export")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 5.5)
                        .background(state.isExporting ? PCTheme.elevatedBg : PCTheme.accentBlue)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)
                .disabled(state.isExporting || scopeCount(state.exportScope) == 0)
            }
            .padding(.top, 4)
        }
        .padding(20)
        .frame(width: 495)
        .background(PCTheme.panelBg)
        .onAppear {
            if state.exportSettings.destinationFolder == nil {
                state.exportSettings.destinationFolder = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            }
            if state.mode == .catalog && state.selectedPhotoIDs.count > 1 {
                state.exportScope = .selected
            } else if state.activePhoto == nil && state.counts.picks > 0 {
                state.exportScope = .picks
            } else {
                state.exportScope = .active
            }
        }
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundColor(PCTheme.textSecondary)
            .frame(width: 78, alignment: .leading)
    }

    private func groupCard<C: View>(_ title: String, @ViewBuilder content: @escaping () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 10, weight: .bold))
                .tracking(0.8)
                .foregroundColor(PCTheme.textMuted)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(PCTheme.cardBg)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(PCTheme.borderSubtle, lineWidth: 1))
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Select Folder"
        if panel.runModal() == .OK, let url = panel.url {
            state.exportSettings.destinationFolder = url
        }
    }
}
