import SwiftUI

struct SyncSettingsSheetView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var target: SyncTarget = .selected

    private var modified: EditSyncMask {
        state.editParams.modifiedGroups()
    }

    private var targetCount: Int {
        state.syncTargetPhotos(target).count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(PCTheme.accentWarm)
                Text("Sync Adjustments")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(PCTheme.textPrimary)
                Spacer()
                if let src = state.activePhoto {
                    Text("From: \(src.filename)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(PCTheme.textMuted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            PCHairline()

            // Target selector
            VStack(alignment: .leading, spacing: 6) {
                Text("APPLY TO")
                    .font(.system(size: 9.5, weight: .bold))
                    .tracking(0.8)
                    .foregroundColor(PCTheme.textMuted)
                Picker("", selection: $target) {
                    ForEach(SyncTarget.allCases) { t in
                        Text("\(t.rawValue) (\(state.syncTargetPhotos(t).count))").tag(t)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            // Group toggles
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("ADJUSTMENT GROUPS")
                        .font(.system(size: 9.5, weight: .bold))
                        .tracking(0.8)
                        .foregroundColor(PCTheme.textMuted)
                    Spacer()
                    Button("Modified") {
                        var m = modified
                        m.cropAndTransform = false
                        m.dodgeAndBurn = false
                        state.syncMask = m
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(PCTheme.accentWarm)
                    .buttonStyle(.plain)

                    Button("All") { state.syncMask = .all }
                        .font(.system(size: 10.5))
                        .foregroundColor(PCTheme.textSecondary)
                        .buttonStyle(.plain)

                    Button("None") { state.syncMask = .none }
                        .font(.system(size: 10.5))
                        .foregroundColor(PCTheme.textSecondary)
                        .buttonStyle(.plain)
                }

                VStack(spacing: 5) {
                    toggleRow("White Balance", subtitle: "Temp, Tint", isOn: $state.syncMask.whiteBalance, isModified: modified.whiteBalance)
                    toggleRow("Exposure & Tone", subtitle: "Exposure, Contrast, Highlights, Shadows, Curves", isOn: $state.syncMask.exposureAndTone, isModified: modified.exposureAndTone)
                    toggleRow("Presence & Detail", subtitle: "Structure, Details, Denoise, Optics, Landscape", isOn: $state.syncMask.presenceAndDetail, isModified: modified.presenceAndDetail)
                    toggleRow("Color & HSL", subtitle: "Saturation, Vibrance, HSL, B&W, Toning, Harmony", isOn: $state.syncMask.colorAndHSL, isModified: modified.colorAndHSL)
                    toggleRow("Creative & Mood", subtitle: "LUT, Matte, Glow, Grain, Vignette, Sunrays", isOn: $state.syncMask.creativeAndMood, isModified: modified.creativeAndMood)
                    toggleRow("Portrait", subtitle: "High Key, Relight", isOn: $state.syncMask.portrait, isModified: modified.portrait)
                    toggleRow("Crop & Transform", subtitle: "Crop, Straighten, Transform", isOn: $state.syncMask.cropAndTransform, isModified: modified.cropAndTransform)
                    toggleRow("Dodge & Burn", subtitle: "Local brush strokes", isOn: $state.syncMask.dodgeAndBurn, isModified: modified.dodgeAndBurn)
                }
                .padding(10)
                .background(PCTheme.cardBg)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(PCTheme.borderSubtle, lineWidth: 1))
            }

            // Match Total Exposure option
            Toggle(isOn: $state.syncMatchExposure) {
                Text("Match Total Exposure")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(PCTheme.textPrimary)
            }
            .toggleStyle(.checkbox)

            if state.isSyncingEdits {
                ProgressView()
                    .progressViewStyle(.linear)
                    .tint(PCTheme.accentWarm)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(state.isSyncingEdits)

                Button {
                    state.syncAdjustments(target: target, mask: state.syncMask, matchExposure: state.syncMatchExposure)
                } label: {
                    Text(state.isSyncingEdits ? "Syncing..." : "Sync \(targetCount) Photo\(targetCount == 1 ? "" : "s")")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(targetCount == 0 ? PCTheme.textMuted : PCTheme.accentForeground)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 5.5)
                        .background(targetCount == 0 || (!state.syncMask.anySelected && !state.syncMatchExposure) ? PCTheme.elevatedBg : PCTheme.accentWarm)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)
                .disabled(state.isSyncingEdits || targetCount == 0 || (!state.syncMask.anySelected && !state.syncMatchExposure))
            }
        }
        .padding(20)
        .frame(width: 460)
        .background(PCTheme.panelBg)
        .onAppear {
            if state.syncTargetPhotos(.selected).isEmpty {
                if !state.syncTargetPhotos(.picks).isEmpty {
                    target = .picks
                } else {
                    target = .currentView
                }
            }
        }
    }

    private func toggleRow(_ title: String, subtitle: String, isOn: Binding<Bool>, isModified: Bool) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 6) {
                Circle()
                    .fill(isModified ? PCTheme.accentWarm : PCTheme.textMuted.opacity(0.25))
                    .frame(width: 6, height: 6)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(PCTheme.textPrimary)
                    Text(subtitle)
                        .font(.system(size: 9.5))
                        .foregroundColor(PCTheme.textMuted)
                }
            }
        }
        .toggleStyle(.checkbox)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
