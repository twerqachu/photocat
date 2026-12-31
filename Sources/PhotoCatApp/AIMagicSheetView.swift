import AppKit
import SwiftUI

struct AIMagicSheetView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var batchProgress: BatchProgressState
    @Environment(\.dismiss) private var dismiss

    private enum ReviewFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case keep = "Keep"
        case remove = "Remove"
        case review = "Review"
        var id: String { rawValue }
    }

    @State private var reviewFilter: ReviewFilter = .all
    @State private var forceConfigView = false

    private var hasLAION: Bool { AIEngine.hasAestheticModel }

    private var targetCount: Int {
        switch state.aiMagicOptions.scope {
        case .all: return state.counts.all
        case .currentView: return state.photos.count
        case .selected: return state.selectedPhotoIDs.count
        }
    }

    private func filteredResults(_ report: AIMagicReport) -> [AIMagicPhotoResult] {
        switch reviewFilter {
        case .all: return report.results
        case .keep: return report.results.filter { $0.verdict == .keep }
        case .remove: return report.results.filter { $0.verdict == .remove }
        case .review: return report.results.filter { $0.verdict == .maybe }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            PCHairline()

            if batchProgress.aiMagicRunning {
                progressBody
            } else if let report = state.lastAIMagicReport, !forceConfigView {
                reviewBody(report)
            } else {
                configBody
            }
        }
        .frame(width: 780, height: 600)
        .background(PCTheme.panelBg)
        .onAppear {
            if state.lastAIMagicReport == nil {
                forceConfigView = true
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(PCTheme.accentWarm)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 8).fill(PCTheme.accentWarmSoft))

            VStack(alignment: .leading, spacing: 1) {
                Text("AI Magic Studio")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(PCTheme.textPrimary)
                HStack(spacing: 6) {
                    Circle()
                        .fill(hasLAION ? PCTheme.pickGreen : PCTheme.accentWarm)
                        .frame(width: 6, height: 6)
                    Text(hasLAION
                         ? "Aesthetic scoring, face analysis and retouch models ready"
                         : "Face analysis and retouch models ready")
                        .font(.system(size: 11))
                        .foregroundColor(PCTheme.textSecondary)
                }
            }

            Spacer()

            Button {
                PCHaptics.tap()
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(PCTheme.textSecondary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(PCTheme.elevatedBg))
            }
            .accessibilityLabel("Close")
            .help("Close")
            .buttonStyle(.plain)
            .pointingHand()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 13)
    }

    // MARK: - Configure Body

    private var configBody: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // Scope Picker
                    VStack(alignment: .leading, spacing: 8) {
                        Text("SCOPE")
                            .font(.system(size: 10.5, weight: .bold))
                            .tracking(0.8)
                            .foregroundColor(PCTheme.textMuted)
                        Picker("", selection: $state.aiMagicOptions.scope) {
                            ForEach(AIMagicScope.allCases) { s in
                                Text(s.rawValue).tag(s)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        Text("\(targetCount) photo\(targetCount == 1 ? "" : "s") will be processed on-device")
                            .font(.system(size: 11.5))
                            .foregroundColor(PCTheme.textSecondary)
                            .monospacedDigit()
                    }
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 10).fill(PCTheme.cardBg))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(PCTheme.borderSubtle, lineWidth: 1))

                    // Options
                    VStack(spacing: 0) {
                        optionRow(
                            icon: "wand.and.stars",
                            title: "Auto-enhance every photo",
                            subtitle: "Picks a look for the scene, then adjusts tone and cleans up portraits",
                            isOn: $state.aiMagicOptions.enhancePhotos
                        )
                        PCHairline().padding(.leading, 40)
                        optionRow(
                            icon: "arrow.triangle.2.circlepath",
                            title: "Overwrite existing edits",
                            subtitle: "Also replaces your own edits; Revert All brings them back",
                            isOn: $state.aiMagicOptions.overwriteExistingEdits
                        )
                        .disabled(!state.aiMagicOptions.enhancePhotos)
                        .opacity(state.aiMagicOptions.enhancePhotos ? 1 : 0.45)
                        PCHairline().padding(.leading, 40)
                        optionRow(
                            icon: "checkmark.seal",
                            title: "Recommend Keep / Remove (AI culling)",
                            subtitle: "Scores appeal, sharpness, blink, exposure & bursts",
                            isOn: $state.aiMagicOptions.recommendCull
                        )
                        PCHairline().padding(.leading, 40)
                        optionRow(
                            icon: "flag.fill",
                            title: "Auto-apply Picks, Rejects & Star ratings",
                            subtitle: "Writes suggested Pick/Reject flags and 1–5 star ratings to catalog",
                            isOn: $state.aiMagicOptions.autoApplyFlagsAndRatings
                        )
                        .disabled(!state.aiMagicOptions.recommendCull)
                        .opacity(state.aiMagicOptions.recommendCull ? 1 : 0.45)
                        PCHairline().padding(.leading, 40)
                        optionRow(
                            icon: "brain.head.profile",
                            title: "Compare looks by score",
                            subtitle: "Renders each look and keeps the best-scoring one (slower)",
                            isOn: $state.aiMagicOptions.deepAestheticCandidateRanking
                        )
                        .disabled(!state.aiMagicOptions.enhancePhotos || !hasLAION)
                        .opacity((state.aiMagicOptions.enhancePhotos && hasLAION) ? 1 : 0.45)
                        PCHairline().padding(.leading, 40)
                        optionRow(
                            icon: "square.stack.3d.up",
                            title: "Auto Multi-Layer (Sky / Subject / Shadows)",
                            subtitle: "Adds editable local layers to recover highlights and lift shadows",
                            isOn: $state.aiMagicOptions.autoMultiLayer
                        )
                        .disabled(!state.aiMagicOptions.enhancePhotos)
                        .opacity(state.aiMagicOptions.enhancePhotos ? 1 : 0.45)
                    }
                    .background(RoundedRectangle(cornerRadius: 10).fill(PCTheme.cardBg))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(PCTheme.borderSubtle, lineWidth: 1))
                }
                .padding(18)
            }

            PCHairline()
            HStack {
                if state.lastAIMagicReport != nil {
                    Button("Back to Last Report") {
                        PCHaptics.tap()
                        forceConfigView = false
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(PCTheme.textSecondary)
                    .buttonStyle(.plain)
                    .pointingHand()
                } else if let undo = state.aiMagicUndo {
                    Button("Revert Last Run (\(undo.entries.count) photos)") {
                        state.revertLastAIMagic()
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(PCTheme.rejectRed)
                    .buttonStyle(.plain)
                    .pointingHand()
                }
                Spacer()
                Button("Cancel") {
                    PCHaptics.tap()
                    dismiss()
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(PCTheme.textSecondary)
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 7).fill(PCTheme.elevatedBg))
                .buttonStyle(.plain)
                .pointingHand()

                Button {
                    PCHaptics.tap()
                    forceConfigView = false
                    state.runAIMagicBatch(options: state.aiMagicOptions)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 12, weight: .bold))
                        Text("Make All Beautiful")
                            .font(.system(size: 12.5, weight: .bold))
                    }
                    .foregroundColor(PCTheme.accentForeground)
                    .padding(.horizontal, 16)
                    .frame(height: 32)
                    .background(RoundedRectangle(cornerRadius: 7).fill(PCTheme.accentWarm))
                }
                .buttonStyle(.plain)
                .pointingHand(targetCount > 0)
                .disabled(targetCount == 0)
                .opacity(targetCount == 0 ? 0.45 : 1)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
    }

    private func optionRow(icon: String, title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(PCTheme.accentWarm)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(PCTheme.textPrimary)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundColor(PCTheme.textSecondary)
            }
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(PCTheme.accentWarm)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Progress Body

    private var progressBody: some View {
        VStack(spacing: 20) {
            Spacer()
            ProgressView()
                .controlSize(.large)
                .tint(PCTheme.accentWarm)

            VStack(spacing: 6) {
                Text(batchProgress.aiMagicTotal > 0
                     ? "Enhancing & scoring \(batchProgress.aiMagicProgress) / \(batchProgress.aiMagicTotal)"
                     : "Preparing AI Magic...")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(PCTheme.textPrimary)
                    .monospacedDigit()

                Text(batchProgress.aiMagicStatus)
                    .font(.system(size: 12))
                    .foregroundColor(PCTheme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            if batchProgress.aiMagicTotal > 0 {
                ProgressView(value: Double(batchProgress.aiMagicProgress), total: Double(max(1, batchProgress.aiMagicTotal)))
                    .progressViewStyle(.linear)
                    .tint(PCTheme.accentWarm)
                    .frame(width: 380)
            }

            HStack(spacing: 10) {
                Button("Run in Background") {
                    PCHaptics.tap()
                    dismiss()
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(PCTheme.textPrimary)
                .padding(.horizontal, 14)
                .frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 7).fill(PCTheme.elevatedBg))
                .buttonStyle(.plain)
                .pointingHand()

                Button("Cancel") {
                    PCHaptics.alignment()
                    state.cancelAIMagicBatch()
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(PCTheme.rejectRed)
                .padding(.horizontal, 14)
                .frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 7).fill(PCTheme.rejectRed.opacity(0.14)))
                .buttonStyle(.plain)
                .pointingHand()
            }
            Spacer()
        }
        .padding(24)
    }

    // MARK: - Review Dashboard

    private func reviewBody(_ report: AIMagicReport) -> some View {
        let items = filteredResults(report)

        return VStack(spacing: 0) {
            // Summary strip
            HStack(spacing: 8) {
                statChip("Enhanced", "\(report.enhancedCount)", PCTheme.accentWarm)
                statChip("Keep", "\(report.keepCount)", PCTheme.pickGreen)
                statChip("Remove", "\(report.removeCount)", PCTheme.rejectRed)
                statChip(report.usedLAIONModel ? "Avg appeal" : "Avg score",
                         String(format: "%.1f/10", report.avgLAIONScore),
                         PCTheme.accentBlue)
                Spacer()
                Text(String(format: "%.1fs", report.durationSeconds))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundColor(PCTheme.textMuted)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)

            // Filter tabs
            HStack(spacing: 6) {
                ForEach(ReviewFilter.allCases) { f in
                    let count: Int = {
                        switch f {
                        case .all: return report.results.count
                        case .keep: return report.keepCount
                        case .remove: return report.removeCount
                        case .review: return report.maybeCount
                        }
                    }()
                    Button {
                        PCHaptics.tap()
                        reviewFilter = f
                    } label: {
                        HStack(spacing: 4) {
                            Text(f.rawValue)
                            Text("\(count)")
                                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                .opacity(0.75)
                        }
                        .font(.system(size: 11.5, weight: reviewFilter == f ? .semibold : .medium))
                        .foregroundColor(reviewFilter == f ? PCTheme.accentForeground : PCTheme.textSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4.5)
                        .background(Capsule().fill(reviewFilter == f ? PCTheme.accentWarm : PCTheme.cardBg))
                    }
                    .buttonStyle(.plain)
                    .pointingHand()
                }
                Spacer()
                if !state.aiMagicOptions.autoApplyFlagsAndRatings {
                    Button("Apply Flags & Ratings") {
                        PCHaptics.level()
                        state.applyAIMagicRecommendations()
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.black)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(Capsule().fill(PCTheme.pickGreen))
                    .buttonStyle(.plain)
                    .pointingHand()
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 10)

            PCHairline()

            ScrollView {
                LazyVGrid(columns: [
                    GridItem(.flexible(), spacing: 10),
                    GridItem(.flexible(), spacing: 10),
                    GridItem(.flexible(), spacing: 10)
                ], spacing: 10) {
                    ForEach(items) { res in
                        AIMagicResultCard(
                            result: res,
                            onSetVerdict: { v in
                                state.setAIMagicResultVerdict(photoID: res.id, verdict: v)
                            },
                            onOpenEdit: {
                                PCHaptics.tap()
                                if let p = state.photos.first(where: { $0.id == res.id }) {
                                    state.selectPhoto(p, openIn: .edit)
                                }
                                dismiss()
                            }
                        )
                    }
                }
                .padding(14)
            }

            PCHairline()

            // Footer
            HStack(spacing: 8) {
                Button("Revert All") {
                    state.revertLastAIMagic()
                    forceConfigView = true
                }
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(PCTheme.rejectRed)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 6).fill(PCTheme.rejectRed.opacity(0.14)))
                .buttonStyle(.plain)
                .pointingHand()

                Button("New Run") {
                    PCHaptics.tap()
                    forceConfigView = true
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(PCTheme.textPrimary)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 6).fill(PCTheme.elevatedBg))
                .buttonStyle(.plain)
                .pointingHand()

                Spacer()

                Button("View Picks") {
                    PCHaptics.tap()
                    state.activeView = .picks
                    state.mode = .catalog
                    Task { await state.refreshCatalog() }
                    dismiss()
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(PCTheme.pickGreen)
                .padding(.horizontal, 11)
                .frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 6).fill(PCTheme.pickGreen.opacity(0.14)))
                .buttonStyle(.plain)
                .pointingHand()

                Button("View Rejects") {
                    PCHaptics.tap()
                    state.activeView = .rejected
                    state.mode = .catalog
                    Task { await state.refreshCatalog() }
                    dismiss()
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(PCTheme.rejectRed)
                .padding(.horizontal, 11)
                .frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 6).fill(PCTheme.rejectRed.opacity(0.14)))
                .buttonStyle(.plain)
                .pointingHand()

                Button("Done") {
                    PCHaptics.tap()
                    dismiss()
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(PCTheme.accentForeground)
                .padding(.horizontal, 16)
                .frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 6).fill(PCTheme.accentWarm))
                .buttonStyle(.plain)
                .pointingHand()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    private func statChip(_ label: String, _ value: String, _ tint: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(tint).frame(width: 6, height: 6)
            Text(label)
                .font(.system(size: 10.5))
                .foregroundColor(PCTheme.textSecondary)
            Text(value)
                .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                .foregroundColor(PCTheme.textPrimary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(PCTheme.cardBg))
        .overlay(Capsule().stroke(PCTheme.borderSubtle, lineWidth: 1))
    }
}

private struct AIMagicResultCard: View {
    let result: AIMagicPhotoResult
    let onSetVerdict: (AIMagicVerdict) -> Void
    let onOpenEdit: () -> Void

    @State private var thumb: NSImage?
    @State private var isHovering = false

    private var verdictColor: Color {
        switch result.verdict {
        case .keep: return PCTheme.pickGreen
        case .maybe: return PCTheme.accentWarm
        case .remove: return PCTheme.rejectRed
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(PCTheme.canvasBg)
                    .frame(height: 116)
                    .overlay(
                        Group {
                            if let thumb {
                                Image(nsImage: thumb)
                                    .resizable()
                                    .scaledToFill()
                            } else {
                                Image(systemName: "photo")
                                    .foregroundColor(PCTheme.textMuted)
                            }
                        }
                    )
                    .clipped()

                HStack {
                    Text(String(format: "%.1f", result.laionScore))
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .foregroundColor(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(Color.black.opacity(0.72)))
                    Spacer()
                    Text(result.verdict.rawValue.uppercased())
                        .font(.system(size: 10, weight: .bold))
                        .tracking(0.5)
                        .foregroundColor(.black)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(verdictColor))
                }
                .padding(6)
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpenEdit)

            VStack(alignment: .leading, spacing: 2) {
                Text(result.filename)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(PCTheme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(result.chosenLookName)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(PCTheme.accentWarm)
                    .lineLimit(1)
                Text(result.verdictReason)
                    .font(.system(size: 10))
                    .foregroundColor(PCTheme.textSecondary)
                    .lineLimit(1)
            }

            HStack(spacing: 4) {
                Button {
                    onSetVerdict(.keep)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "flag.fill").font(.system(size: 10))
                        Text("Keep").font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundColor(result.verdict == .keep ? .black : PCTheme.pickGreen)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 5).fill(result.verdict == .keep ? PCTheme.pickGreen : PCTheme.pickGreen.opacity(0.14)))
                }
                .buttonStyle(.plain)
                .pointingHand()

                Button {
                    onSetVerdict(.remove)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 10))
                        Text("Remove").font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundColor(result.verdict == .remove ? .black : PCTheme.rejectRed)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 5).fill(result.verdict == .remove ? PCTheme.rejectRed : PCTheme.rejectRed.opacity(0.14)))
                }
                .buttonStyle(.plain)
                .pointingHand()
            }
        }
        .padding(7)
        .background(RoundedRectangle(cornerRadius: 8).fill(PCTheme.cardBg))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isHovering ? verdictColor.opacity(0.65) : PCTheme.borderSubtle, lineWidth: 1)
        )
        .onHover { isHovering = $0 }
        .task(id: result.thumbPath) {
            let path = result.thumbPath
            guard !path.isEmpty else { return }
            if let cached = ThumbnailCache.shared.image(forPath: path) {
                thumb = cached
                return
            }
            if let ns = await Task.detached(priority: .utility, operation: {
                NSImage(contentsOfFile: path)
            }).value {
                ThumbnailCache.shared.store(ns, forPath: path)
                thumb = ns
            }
        }
    }
}
