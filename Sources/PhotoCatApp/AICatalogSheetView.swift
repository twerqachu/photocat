import SwiftUI

struct AICatalogSheetView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(PCTheme.accentWarmSoft)
                        .frame(width: 34, height: 34)
                    Image(systemName: "wand.and.sparkles")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(PCTheme.accentWarm)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("AI Auto-Catalog")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(PCTheme.textPrimary)
                    Text("On-device Apple Vision · private & local")
                        .font(.system(size: 11))
                        .foregroundColor(PCTheme.textMuted)
                }
                Spacer()
                if state.aiSummary.analyzed > 0 {
                    Text("\(state.aiSummary.analyzed) tagged")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(PCTheme.accentWarm)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(PCTheme.accentWarmSoft)
                        .clipShape(Capsule())
                }
            }

            PCHairline()

            // Scope
            VStack(alignment: .leading, spacing: 6) {
                Text("SCOPE")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundColor(PCTheme.textMuted)
                Picker("", selection: $state.aiCriteria.scope) {
                    ForEach(AICatalogScope.allCases) { scope in
                        Text(scopeLabel(scope)).tag(scope)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Toggle("Re-analyze already tagged photos", isOn: $state.aiCriteria.reanalyzeExisting)
                    .font(.system(size: 11.5))
                    .foregroundColor(PCTheme.textSecondary)
            }

            // Criteria toggles
            VStack(alignment: .leading, spacing: 7) {
                Text("CRITERIA")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundColor(PCTheme.textMuted)

                criterionRow(
                    isOn: $state.aiCriteria.detectSceneAndTags,
                    icon: "tag",
                    title: "Scene & Keyword Tags",
                    subtitle: "Portrait, Landscape, Snow, Night, Architecture, Animals, Food"
                )
                criterionRow(
                    isOn: $state.aiCriteria.detectQualityAndFocus,
                    icon: "viewfinder",
                    title: "Sharpness & Aesthetics",
                    subtitle: "Separates crisp Best Shots from Blurry / Soft frames"
                )
                criterionRow(
                    isOn: $state.aiCriteria.detectFacesAndEyes,
                    icon: "eye",
                    title: "Faces & Closed Eyes",
                    subtitle: "Counts faces and detects blinks via eye aspect ratio"
                )
                criterionRow(
                    isOn: $state.aiCriteria.detectLightingMood,
                    icon: "sun.max",
                    title: "Lighting & Mood",
                    subtitle: "Golden Hour, Bright / Snow, Low-Key, Cool, Exposure alerts"
                )
                criterionRow(
                    isOn: $state.aiCriteria.detectBurstsAndDuplicates,
                    icon: "square.stack.3d.down.right",
                    title: "Burst & Similar Duplicates",
                    subtitle: "Clusters near-duplicates and picks the sharpest frame"
                )
            }
            .padding(10)
            .background(PCTheme.cardBg)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(PCTheme.borderSubtle, lineWidth: 1))

            // Custom criteria keywords
            VStack(alignment: .leading, spacing: 6) {
                Text("CUSTOM KEYWORDS")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundColor(PCTheme.textMuted)
                TextField("e.g. snow, mountain, hat", text: $state.aiCriteria.customKeywords)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
            }

            // Optional automated actions
            VStack(alignment: .leading, spacing: 6) {
                Text("AUTO ACTIONS")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundColor(PCTheme.textMuted)
                Toggle("Create albums by category & custom keywords", isOn: $state.aiCriteria.autoCreateAlbums)
                    .font(.system(size: 11.5))
                Toggle("Flag Best Shots & burst winners as Pick", isOn: $state.aiCriteria.autoPickBest)
                    .font(.system(size: 11.5))
                Toggle("Flag Blurry / Closed Eyes frames as Reject", isOn: $state.aiCriteria.autoRejectDefects)
                    .font(.system(size: 11.5))
            }
            .padding(10)
            .background(PCTheme.cardBg)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(PCTheme.borderSubtle, lineWidth: 1))

            if state.isOrganizingAI {
                VStack(alignment: .leading, spacing: 5) {
                    ProgressView(
                        value: state.aiOrganizeTotal > 0 ? Double(state.aiOrganizeProgress) : 0,
                        total: max(1, Double(state.aiOrganizeTotal))
                    )
                    .progressViewStyle(.linear)
                    .tint(PCTheme.accentWarm)
                    Text(state.aiOrganizeStatus)
                        .font(.system(size: 11))
                        .foregroundColor(PCTheme.textSecondary)
                }
            }

            HStack {
                if state.aiSummary.analyzed > 0 {
                    Button("Clear All AI Tags") {
                        Task {
                            let all = await state.catalog.fetchPhotos(
                                view: .all, search: "", minRating: 0, flagFilter: -2,
                                rawOnly: false, editedOnly: false, sortField: .added, sortDesc: true
                            )
                            state.clearAITags(for: Set(all.map(\.id)))
                        }
                    }
                    .font(.system(size: 11.5))
                    .foregroundColor(PCTheme.rejectRed)
                    .buttonStyle(.plain)
                    .disabled(state.isOrganizingAI)
                }
                Spacer()
                Button("Close") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                if state.isOrganizingAI {
                    Button("Cancel") {
                        state.cancelAIAutoCatalog()
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button {
                        state.runAIAutoCatalog(criteria: state.aiCriteria)
                        dismiss()
                    } label: {
                        Label("Run AI Catalog", systemImage: "sparkles")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(PCTheme.accentForeground)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(state.aiCriteria.anyCriterionEnabled ? PCTheme.accentWarm : PCTheme.textMuted.opacity(0.4))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .disabled(!state.aiCriteria.anyCriterionEnabled || state.counts.all == 0)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(18)
        .frame(width: 440)
        .background(PCTheme.panelBg)
    }

    private func scopeLabel(_ scope: AICatalogScope) -> String {
        switch scope {
        case .all: return "All (\(state.counts.all))"
        case .currentView: return "View (\(state.photos.count))"
        case .selected: return "Selected (\(state.selectedPhotoIDs.count))"
        }
    }

    private func criterionRow(isOn: Binding<Bool>, icon: String, title: String, subtitle: String) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(isOn.wrappedValue ? PCTheme.accentWarm : PCTheme.textMuted)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(PCTheme.textPrimary)
                    Text(subtitle)
                        .font(.system(size: 9.5))
                        .foregroundColor(PCTheme.textMuted)
                }
            }
        }
        .toggleStyle(.checkbox)
    }
}
