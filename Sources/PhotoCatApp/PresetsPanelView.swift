import CPhotoCatCore
import SwiftUI

private struct AIModelPreviewCard: View, Equatable {
    static func == (lhs: AIModelPreviewCard, rhs: AIModelPreviewCard) -> Bool {
        lhs.style == rhs.style
            && lhs.preview === rhs.preview
            && lhs.isActive == rhs.isActive
            && lhs.isEnabled == rhs.isEnabled
            && lhs.aspectRatio == rhs.aspectRatio
            && lhs.showBadge == rhs.showBadge
    }

    let style: RSFNetStyle
    let preview: CGImage?
    let isActive: Bool
    let isEnabled: Bool
    let aspectRatio: CGFloat
    let showBadge: Bool
    let onApply: () -> Void
    let onHoverChange: (Bool) -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: onApply) {
            Color.clear
                .frame(maxWidth: .infinity)
                .aspectRatio(aspectRatio, contentMode: .fit)
                .overlay {
                    if let cg = preview {
                        Image(decorative: cg, scale: 1.0)
                            .resizable()
                            .scaledToFill()
                    } else {
                        PCTheme.cardBg
                            .overlay(ProgressView().controlSize(.mini))
                    }
                }
                .clipped()
            .overlay(alignment: .topTrailing) {
                if isActive {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundColor(PCTheme.accentWarm)
                        .background(Circle().fill(Color.black.opacity(0.65)))
                        .padding(3.5)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if showBadge {
                    Text(style.shortLabel)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .foregroundColor(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1.5)
                        .background(Color.black.opacity(0.68))
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                        .padding(3)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(
                        isActive ? PCTheme.accentWarm : (isHovering ? Color.white.opacity(0.32) : PCTheme.borderSubtle),
                        lineWidth: isActive ? 2 : 1
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHand()
        .padding(1.5)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
            onHoverChange(hovering)
        }
        .disabled(!isEnabled)
        .help(style.helpText)
        .accessibilityLabel("\(style.shortLabel) look")
        .accessibilityHint(style.summary)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

struct RSFNetStyleStrip: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var thumbStore: PreviewThumbStore
    @AppStorage("photocat.showResearchLooks") private var showResearchLooks = false

    private func modelCard(_ style: RSFNetStyle, aspectRatio: CGFloat, showBadge: Bool) -> some View {
        let isActive = state.editParams.rsfnet_style == style.rawValue
        return AIModelPreviewCard(
            style: style,
            preview: thumbStore.rsfnetPreviews[style.rawValue],
            isActive: isActive,
            isEnabled: state.hasRSFNet && state.activePhoto != nil,
            aspectRatio: aspectRatio,
            showBadge: showBadge,
            onApply: {
                let amt: Float = state.editParams.rsfnet_amount > 0.5 ? state.editParams.rsfnet_amount : 100
                state.applyRSFNet(isActive ? nil : style, amount: amt)
            },
            onHoverChange: { hovering in
                if hovering {
                    PCHaptics.scrollTick(minInterval: 0.075)
                    state.beginHoverPreview(rsfStyle: style)
                } else {
                    state.endHoverPreview(matchingKey: "rsf:\(style.rawValue)")
                }
            }
        )
        .equatable()
    }

    var body: some View {
        let activeStyle = state.editParams.rsfnet_style
        let isRetouchActive = activeStyle > 0
        let canRevert = isRetouchActive || state.vlmResult != nil
        let primary = state.availablePrimaryRetouchStyles
        let others = state.availableComparisonRetouchStyles

        VStack(alignment: .leading, spacing: 7) {
            // Local VLM AI Director (Qwen3.5-4B via C/llama.cpp Metal)
            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "brain.head.profile")
                        .font(.system(size: 10))
                        .foregroundColor(PCTheme.textMuted)
                    TextField("Goal or mood (optional)...", text: $state.vlmPrompt)
                        .textFieldStyle(.plain)
                        .font(.system(size: 10.5))
                        .onSubmit {
                            state.resignTextFocus()
                            state.runVLMRetouch()
                        }
                        .onExitCommand { state.resignTextFocus() }
                }
                .padding(.horizontal, 7)
                .frame(height: 24)
                .background(PCTheme.canvasBg.opacity(0.65))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(PCTheme.borderSubtle, lineWidth: 1))

                Button {
                    state.resignTextFocus()
                    state.runVLMRetouch()
                } label: {
                    HStack(spacing: 4) {
                        if state.isRunningVLM {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.65)
                                .frame(width: 11, height: 11)
                        } else {
                            Image(systemName: "sparkles")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        Text(state.isRunningVLM ? "..." : "Retouch")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundColor(PCTheme.accentForeground)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(PCTheme.accentWarm)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .fixedSize()
                .disabled(state.isRunningVLM || state.activePhoto == nil)
                .help("Look at the photo and retouch it. Runs on this Mac with Qwen3.5-4B.")
            }

            if state.isRunningVLM && !state.vlmStatusText.isEmpty {
                Text(state.vlmStatusText)
                    .font(.system(size: 10))
                    .foregroundColor(PCTheme.accentWarm)
                    .lineLimit(1)
            } else if let res = state.vlmResult {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Text(res.scene)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.white)
                            .lineLimit(1)
                        Text(res.baseModelBadge)
                            .font(.system(size: 10, weight: .bold).monospacedDigit())
                            .foregroundColor(PCTheme.accentWarm)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(PCTheme.accentWarmSoft)
                            .clipShape(Capsule())
                        Spacer()
                        if let ms = res.inference_ms {
                            Text(String(format: "%.1fs", ms / 1000.0))
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundColor(PCTheme.textMuted)
                        }
                        Button {
                            state.vlmResult = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(PCTheme.textMuted)
                        }
                        .accessibilityLabel("Dismiss")
                        .help("Dismiss")
                        .buttonStyle(.plain)
                        .pointingHand()
                    }
                    if !res.diagnosis.isEmpty {
                        Text(res.diagnosis)
                            .font(.system(size: 10))
                            .foregroundColor(PCTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !res.plan.isEmpty {
                        Text(res.plan)
                            .font(.system(size: 10))
                            .foregroundColor(PCTheme.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let notes = res.critique_notes, !notes.isEmpty {
                        HStack(spacing: 4) {
                            ForEach(notes, id: \.self) { note in
                                Text("✓ \(note)")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundColor(PCTheme.pickGreen)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(PCTheme.pickGreen.opacity(0.14))
                                    .clipShape(Capsule())
                            }
                        }
                    }
                }
                .padding(7)
                .background(PCTheme.canvasBg.opacity(0.55))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(PCTheme.accentWarm.opacity(0.28), lineWidth: 1))
            }

            if !primary.isEmpty || !others.isEmpty {
                // Research-only looks stay folded unless one is in use, or nothing else is installed.
                let othersOpen = showResearchLooks || primary.isEmpty
                    || others.contains { $0.rawValue == activeStyle }
                VStack(spacing: 0) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 2), spacing: 0) {
                        ForEach(primary) { style in
                            modelCard(style, aspectRatio: 1.9, showBadge: true)
                        }
                    }

                    if !others.isEmpty && !primary.isEmpty {
                        Button {
                            withAnimation(.easeOut(duration: 0.15)) { showResearchLooks.toggle() }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: othersOpen ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 10, weight: .semibold))
                                Text("More looks")
                                    .font(.system(size: 10.5, weight: .medium))
                                Text("non-commercial")
                                    .font(.system(size: 10))
                                    .foregroundColor(PCTheme.textMuted)
                                Spacer()
                            }
                            .foregroundColor(PCTheme.textSecondary)
                            .frame(height: 24)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 3)
                        .help("Looks from RSFNet, whose licence allows non-commercial use only")
                    }

                    if othersOpen {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 4), spacing: 0) {
                            ForEach(others) { style in
                                modelCard(style, aspectRatio: 1.3, showBadge: true)
                            }
                        }
                    }
                }
                .padding(-1.5)
                .onHover { hovering in
                    if !hovering {
                        state.endHoverPreview()
                    }
                }
            }

            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    GeometryReader { geo in
                        let w = max(geo.size.width, 1)
                        let pct = min(max(Double(state.editParams.rsfnet_amount) / 100.0, 0), 1)
                        let thumbX = pct * w
                        let midY = geo.size.height * 0.5
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.white.opacity(isRetouchActive ? 0.16 : 0.08))
                                .frame(height: 3.5)
                            Capsule()
                                .fill(isRetouchActive ? PCTheme.accentWarm : PCTheme.textMuted.opacity(0.45))
                                .frame(width: max(0, thumbX), height: 3.5)
                            Circle()
                                .fill(isRetouchActive ? Color.white : PCTheme.textMuted.opacity(0.6))
                                .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                                .frame(width: 12, height: 12)
                                .position(x: thumbX, y: midY)
                        }
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { g in
                                    guard isRetouchActive else { return }
                                    let norm = min(max(g.location.x / w, 0), 1)
                                    state.updateParams({ $0.rsfnet_amount = Float((norm * 100.0).rounded()) })
                                }
                                .onEnded { _ in
                                    guard isRetouchActive else { return }
                                    state.commitUndoSnapshot()
                                }
                        )
                        .onTapGesture(count: 2) {
                            guard isRetouchActive else { return }
                            state.updateParams({ $0.rsfnet_amount = 100 }, commit: true)
                        }
                    }
                    .frame(height: 20)
                    .allowsHitTesting(isRetouchActive)

                    Text("\(Int(state.editParams.rsfnet_amount.rounded()))%")
                        .font(.system(size: 10.5, weight: isRetouchActive ? .semibold : .regular).monospacedDigit())
                        .foregroundColor(isRetouchActive ? PCTheme.textPrimary : PCTheme.textMuted)
                        .frame(width: 32, alignment: .trailing)
                }
                .opacity(isRetouchActive ? 1.0 : 0.45)

                Button {
                    state.applyRSFNet(nil)
                } label: {
                    Label("Revert", systemImage: "arrow.counterclockwise")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(canRevert ? PCTheme.rejectRed : PCTheme.textMuted)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(canRevert ? PCTheme.rejectRed.opacity(0.12) : PCTheme.cardBg.opacity(0.6))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(canRevert ? PCTheme.rejectRed.opacity(0.32) : PCTheme.borderSubtle, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .disabled(!canRevert)
            }
            .frame(height: 26)
            .padding(.top, 2)
        }
        .onAppear {
            state.generateRSFNetPreviewsIfNeeded()
        }
    }
}

struct PresetsSectionCard: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var thumbStore: PreviewThumbStore
    @Binding var isExpanded: Bool
    @State private var searchText = ""
    @State private var isSearchOpen = false
    @FocusState private var isSearchFocused: Bool
    @State private var selectedTab: PresetTab = .forThisPhoto
    @State private var collapsedCategories: Set<String> = []

    enum PresetTab: String, CaseIterable, Identifiable {
        case forThisPhoto = "For Photo"
        case collections = "All"
        case favorites = "Favorites"
        case custom = "Mine"
        var id: String { rawValue }
    }

    private var filteredPresets: [PresetItem] {
        var list = state.presets
        if !searchText.isEmpty {
            let q = searchText.lowercased()
            list = list.filter {
                $0.name.lowercased().contains(q) ||
                $0.category.lowercased().contains(q) ||
                $0.tags.lowercased().contains(q)
            }
        }
        switch selectedTab {
        case .favorites:
            return list.filter { $0.isFavorite }
        case .custom:
            return list.filter { !$0.isBuiltin }
        default:
            return list
        }
    }

    private var orderedCategories: [String] {
        let base = ["Essentials", "Landscape", "Cinematic", "Film", "Monochrome", "Portrait", "Custom"]
        let present = Set(filteredPresets.map(\.category))
        var result = base.filter { present.contains($0) }
        let extra = present.subtracting(base).sorted()
        result.append(contentsOf: extra)
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Card header matching ToolDisclosureCard
            HStack(spacing: 7) {
                Button {
                    PCHaptics.tap()
                    withAnimation(.easeInOut(duration: 0.16)) {
                        isExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 7) {
                        let hasAI = state.editParams.rsfnet_style > 0
                        Image(systemName: "sparkles")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor((state.hasActiveLook || hasAI) ? PCTheme.accentWarm : PCTheme.textMuted)
                            .frame(width: 16)
                        Text("Presets")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(PCTheme.textPrimary)
                        if state.hasActiveLook {
                            Text(state.activePresetName)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(PCTheme.accentWarm)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(PCTheme.accentWarmSoft)
                                .clipShape(Capsule())
                                .lineLimit(1)
                        } else if hasAI {
                            Text(RSFNetStyle(rawValue: state.editParams.rsfnet_style)?.shortLabel ?? "AI")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(PCTheme.accentWarm)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(PCTheme.accentWarmSoft)
                                .clipShape(Capsule())
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHand()

                Menu {
                    Button("Import Preset (.pcpreset)...") {
                        state.importPresetFile()
                    }
                    Button("Export Current Preset...") {
                        state.exportActivePresetFile()
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 12.5))
                        .foregroundColor(PCTheme.textSecondary)
                }
                .accessibilityLabel("Import or export presets")
                .help("Import or export presets")
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()

                Button {
                    PCHaptics.tap()
                    withAnimation(.easeInOut(duration: 0.16)) {
                        isExpanded.toggle()
                    }
                } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(PCTheme.textMuted)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(isExpanded ? "Collapse presets" : "Expand presets")
                .help(isExpanded ? "Collapse presets" : "Expand presets")
                .buttonStyle(.plain)
                .pointingHand()
            }
            .frame(height: 20)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            if isExpanded {
                PCHairline()

                VStack(alignment: .leading, spacing: 10) {
                    // AI Retouch above Presets
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 6) {
                            Image(systemName: "wand.and.stars")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundColor(state.editParams.rsfnet_style > 0 ? PCTheme.accentWarm : PCTheme.textMuted)
                            Text("AI Retouch")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(PCTheme.textPrimary)
                            Spacer()
                            if state.editParams.rsfnet_style > 0 {
                                let aiEnabled = state.editParams.isToolEnabled(UInt32(PC_TOOL_AI_RETOUCH))
                                Button {
                                    PCHaptics.tap()
                                    state.updateParams({ $0.toggleTool(UInt32(PC_TOOL_AI_RETOUCH)) }, commit: true)
                                } label: {
                                    Image(systemName: aiEnabled ? "eye" : "eye.slash")
                                        .font(.system(size: 10.5))
                                        .foregroundColor(aiEnabled ? PCTheme.textSecondary : PCTheme.textMuted)
                                        .frame(width: 20, height: 18)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .pointingHand()
                                .help(aiEnabled ? "Disable AI Retouch" : "Enable AI Retouch")
                            }
                        }
                        .frame(height: 18)
                        RSFNetStyleStrip()
                    }

                    PCHairline()

                    // 4 compact pill tabs + trailing search toggle
                    HStack(spacing: 2) {
                        ForEach(PresetTab.allCases) { tab in
                            let active = selectedTab == tab
                            Button {
                                PCHaptics.tap()
                                selectedTab = tab
                            } label: {
                                Text(tab.rawValue)
                                    .lineLimit(1)
                                    .fixedSize()
                                    .font(.system(size: 10, weight: active ? .semibold : .medium))
                                    .foregroundColor(active ? .white : PCTheme.textMuted)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 4)
                                    .background(active ? PCTheme.elevatedBg : Color.clear)
                                    .clipShape(RoundedRectangle(cornerRadius: 5))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .pointingHand()
                        }

                        Button {
                            PCHaptics.tap()
                            withAnimation(.easeOut(duration: 0.14)) {
                                if isSearchOpen {
                                    isSearchOpen = false
                                    searchText = ""
                                    isSearchFocused = false
                                    state.resignTextFocus()
                                } else {
                                    isSearchOpen = true
                                    isSearchFocused = true
                                }
                            }
                        } label: {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 10, weight: (isSearchOpen || !searchText.isEmpty) ? .semibold : .medium))
                                .foregroundColor(!searchText.isEmpty ? PCTheme.accentWarm : (isSearchOpen ? .white : PCTheme.textMuted))
                                .frame(width: 26)
                                .padding(.vertical, 4)
                                .background((isSearchOpen || !searchText.isEmpty) ? PCTheme.elevatedBg : Color.clear)
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Search presets")
                        .help("Search presets")
                        .buttonStyle(.plain)
                        .pointingHand()
                    }
                    .padding(2)
                    .background(PCTheme.canvasBg.opacity(0.7))
                    .clipShape(RoundedRectangle(cornerRadius: 6))

                    if isSearchOpen || !searchText.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 11))
                                .foregroundColor(PCTheme.textMuted)
                            TextField("Search presets...", text: $searchText)
                                .textFieldStyle(.plain)
                                .font(.system(size: 11.5))
                                .focused($isSearchFocused)
                                .onSubmit { state.resignTextFocus() }
                                .onExitCommand {
                                    withAnimation(.easeOut(duration: 0.14)) {
                                        searchText = ""
                                        isSearchOpen = false
                                        isSearchFocused = false
                                    }
                                    state.resignTextFocus()
                                }
                            Button {
                                if !searchText.isEmpty {
                                    searchText = ""
                                } else {
                                    withAnimation(.easeOut(duration: 0.14)) {
                                        isSearchOpen = false
                                        isSearchFocused = false
                                    }
                                    state.resignTextFocus()
                                }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 10))
                                    .foregroundColor(PCTheme.textMuted)
                            }
                            .accessibilityLabel(!searchText.isEmpty ? "Clear search" : "Close search")
                            .help(!searchText.isEmpty ? "Clear search" : "Close search")
                            .buttonStyle(.plain)
                            .pointingHand()
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4.5)
                        .background(PCTheme.canvasBg.opacity(0.65))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(PCTheme.borderSubtle, lineWidth: 1))
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }

                    if selectedTab == .forThisPhoto {
                        let pills = state.scenePills
                        if !pills.isEmpty {
                            HStack(spacing: 4) {
                                ForEach(pills.prefix(4), id: \.self) { pill in
                                    Text(pill)
                                        .font(.system(size: 10, weight: .medium))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.9)
                                        .foregroundColor(PCTheme.accentWarm)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(PCTheme.accentWarm.opacity(0.14))
                                        .clipShape(Capsule())
                                }
                            }
                        }

                        if !searchText.isEmpty {
                            if filteredPresets.isEmpty {
                                Text("No matching presets")
                                    .font(.system(size: 11))
                                    .foregroundColor(PCTheme.textMuted)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                            } else {
                                presetGrid(filteredPresets)
                            }
                        } else {
                            let recommended = state.recommendedPresetIDs.compactMap { id in
                                filteredPresets.first(where: { $0.id == id })
                            }
                            let topItems = recommended.isEmpty ? Array(filteredPresets.prefix(6)) : Array(recommended.prefix(6))
                            if !topItems.isEmpty {
                                presetGrid(topItems)
                            }
                            Button {
                                selectedTab = .collections
                            } label: {
                                HStack {
                                    Text("All Collections (\(state.presets.count))")
                                        .font(.system(size: 10.5, weight: .medium))
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 10, weight: .semibold))
                                }
                                .foregroundColor(PCTheme.textSecondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5.5)
                                .background(PCTheme.elevatedBg.opacity(0.75))
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .pointingHand()
                        }
                    } else if selectedTab == .collections {
                        VStack(alignment: .leading, spacing: 12) {
                            collectionsContent
                        }
                    } else {
                        if filteredPresets.isEmpty {
                            VStack(spacing: 6) {
                                Image(systemName: selectedTab == .favorites ? "star" : "sparkles")
                                    .font(.system(size: 18))
                                    .foregroundColor(PCTheme.textMuted)
                                Text(selectedTab == .favorites ? "No favorites" : "No custom presets")
                                    .font(.system(size: 11))
                                    .foregroundColor(PCTheme.textMuted)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                        } else {
                            presetGrid(filteredPresets)
                        }
                    }

                    // Single-row Amount slider + Reset when a preset look is active
                    if state.hasActiveLook {
                        PCHairline()
                        HStack(spacing: 8) {
                            HStack(spacing: 6) {
                                GeometryReader { geo in
                                    let w = max(geo.size.width, 1)
                                    let pct = min(max(Double(state.presetAmount), 0), 1)
                                    let thumbX = pct * w
                                    let midY = geo.size.height * 0.5
                                    ZStack(alignment: .leading) {
                                        Capsule()
                                            .fill(Color.white.opacity(0.16))
                                            .frame(height: 3.5)
                                        Capsule()
                                            .fill(PCTheme.accentWarm)
                                            .frame(width: max(0, thumbX), height: 3.5)
                                        Circle()
                                            .fill(Color.white)
                                            .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                                            .frame(width: 12, height: 12)
                                            .position(x: thumbX, y: midY)
                                    }
                                    .contentShape(Rectangle())
                                    .gesture(
                                        DragGesture(minimumDistance: 0)
                                            .onChanged { g in
                                                let norm = Float(min(max(g.location.x / w, 0), 1))
                                                state.setPresetAmount(norm, commit: false)
                                            }
                                            .onEnded { _ in
                                                state.setPresetAmount(state.presetAmount, commit: true)
                                            }
                                    )
                                    .onTapGesture(count: 2) {
                                        state.setPresetAmount(1.0, commit: true)
                                    }
                                }
                                .frame(height: 20)

                                Text("\(Int((state.presetAmount * 100).rounded()))%")
                                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                    .foregroundColor(PCTheme.textPrimary)
                                    .frame(width: 32, alignment: .trailing)
                            }

                            Button {
                                state.resetAllEdits()
                            } label: {
                                Text("Reset")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundColor(PCTheme.textSecondary)
                                    .padding(.horizontal, 8)
                                    .frame(height: 24)
                                    .background(PCTheme.elevatedBg)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(PCTheme.borderSubtle, lineWidth: 1))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .pointingHand()
                            .fixedSize()
                        }
                        .frame(height: 26)
                    }
                }
                .padding(10)
            }
        }
        .background(PCTheme.cardBg)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(isExpanded || state.hasActiveLook ? PCTheme.borderStrong : PCTheme.borderSubtle, lineWidth: 1))
        .onAppear {
            state.generatePresetPreviewsIfNeeded()
        }
        .onChange(of: isExpanded) { _, expanded in
            if !expanded {
                state.endHoverPreview()
            }
        }
        .onDisappear {
            state.endHoverPreview()
        }
    }

    @ViewBuilder
    private var collectionsContent: some View {
        ForEach(orderedCategories, id: \.self) { category in
            let items = filteredPresets.filter { $0.category == category }
            if !items.isEmpty {
                let isCollapsed = collapsedCategories.contains(category)
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        PCHaptics.tap()
                        withAnimation(.easeInOut(duration: 0.14)) {
                            if isCollapsed { collapsedCategories.remove(category) }
                            else { collapsedCategories.insert(category) }
                        }
                    } label: {
                        HStack {
                            Text(category)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(PCTheme.textPrimary)
                            Text("(\(items.count))")
                                .font(.system(size: 10.5))
                                .foregroundColor(PCTheme.textMuted)
                            Spacer()
                            Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                                .font(.system(size: 10))
                                .foregroundColor(PCTheme.textMuted)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .pointingHand()

                    if !isCollapsed {
                        presetGrid(items)
                    }
                }
            }
        }
    }

    private func presetGrid(_ items: [PresetItem]) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 0), GridItem(.flexible(), spacing: 0)], spacing: 0) {
            ForEach(items) { preset in
                PresetPreviewCard(
                    preset: preset,
                    preview: thumbStore.presetPreviews[preset.id],
                    isActive: state.activePresetID == preset.id,
                    onApply: { state.applyPreset(preset) },
                    onToggleFav: { state.togglePresetFavorite(preset) },
                    onDelete: preset.isBuiltin ? nil : { state.deletePreset(preset) },
                    onHoverChange: { hovering in
                        if hovering {
                            PCHaptics.scrollTick(minInterval: 0.075)
                            state.beginHoverPreview(preset: preset)
                        } else {
                            state.endHoverPreview(matchingKey: "preset:\(preset.id)")
                        }
                    }
                )
                .equatable()
                .id(preset.id)
            }
        }
        .padding(-2.5)
        .onHover { hovering in
            if !hovering {
                state.endHoverPreview()
            }
        }
    }
}

private struct PresetPreviewCard: View, Equatable {
    static func == (lhs: PresetPreviewCard, rhs: PresetPreviewCard) -> Bool {
        lhs.preset.id == rhs.preset.id
            && lhs.preset.name == rhs.preset.name
            && lhs.preset.isFavorite == rhs.preset.isFavorite
            && lhs.preview === rhs.preview
            && lhs.isActive == rhs.isActive
    }

    let preset: PresetItem
    let preview: CGImage?
    let isActive: Bool
    let onApply: () -> Void
    let onToggleFav: () -> Void
    let onDelete: (() -> Void)?
    let onHoverChange: (Bool) -> Void

    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Color.clear
                .frame(maxWidth: .infinity)
                .aspectRatio(1.48, contentMode: .fit)
                .overlay {
                    if let cg = preview {
                        Image(decorative: cg, scale: 1.0)
                            .resizable()
                            .scaledToFill()
                    } else {
                        PCTheme.cardBg
                            .overlay(
                                Image(systemName: "sparkles")
                                    .font(.system(size: 16))
                                    .foregroundColor(PCTheme.textMuted)
                            )
                    }
                }
                .clipped()
                .overlay(alignment: .top) {
                    HStack {
                        if isActive {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 13))
                                .foregroundColor(PCTheme.accentWarm)
                                .background(Circle().fill(Color.black.opacity(0.6)))
                                .padding(5)
                        }
                        Spacer()
                        if preset.isFavorite || isHovering {
                            Button(action: onToggleFav) {
                                Image(systemName: preset.isFavorite ? "star.fill" : "star")
                                    .font(.system(size: 10))
                                    .foregroundColor(preset.isFavorite ? PCTheme.accentWarm : .white.opacity(0.9))
                                    .padding(4.5)
                                    .background(Color.black.opacity(0.55))
                                    .clipShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .pointingHand()
                            .padding(4)
                        }
                    }
                }
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(
                        isActive ? PCTheme.accentWarm : (isHovering ? Color.white.opacity(0.28) : PCTheme.borderSubtle),
                        lineWidth: isActive ? 2 : 1
                    )
            )
            .shadow(color: isActive ? PCTheme.accentWarm.opacity(0.28) : .clear, radius: 5)

            Text(preset.name)
                .font(.system(size: 10.5, weight: isActive ? .semibold : .medium))
                .foregroundColor(isActive ? PCTheme.accentWarm : (isHovering ? .white : PCTheme.textPrimary))
                .lineLimit(1)
        }
        .padding(2.5)
        .contentShape(Rectangle())
        .pointingHand()
        .onHover { hovering in
            isHovering = hovering
            onHoverChange(hovering)
        }
        .onTapGesture(perform: onApply)
        .help(preset.description)
        .contextMenu {
            Button("Apply Preset", action: onApply)
            Button(preset.isFavorite ? "Unfavorite" : "Add to Favorites", action: onToggleFav)
            if let del = onDelete {
                Divider()
                Button("Delete Preset", role: .destructive, action: del)
            }
        }
    }
}

struct SavePresetSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var category = "Custom"
    @State private var tags = ""
    @State private var desc = ""

    private let categories = ["Custom", "Essentials", "Landscape", "Cinematic", "Film", "Monochrome", "Portrait"]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "plus.square.on.square")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(PCTheme.accentWarm)
                Text("Save Preset")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(PCTheme.textPrimary)
                Spacer()
            }

            PCHairline()

            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Preset Name").font(.system(size: 11, weight: .medium)).foregroundColor(PCTheme.textSecondary)
                    TextField("e.g. Moody Golden Dusk", text: $name)
                        .textFieldStyle(.roundedBorder)
                }

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Collection").font(.system(size: 11, weight: .medium)).foregroundColor(PCTheme.textSecondary)
                        Picker("", selection: $category) {
                            ForEach(categories, id: \.self) { Text($0).tag($0) }
                        }
                        .labelsHidden()
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Tags").font(.system(size: 11, weight: .medium)).foregroundColor(PCTheme.textSecondary)
                        TextField("warm, landscape, film", text: $tags)
                            .textFieldStyle(.roundedBorder)
                    }
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("Description").font(.system(size: 11, weight: .medium)).foregroundColor(PCTheme.textSecondary)
                    TextField("Optional notes", text: $desc)
                        .textFieldStyle(.roundedBorder)
                }
            }
            .padding(12)
            .background(PCTheme.cardBg)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(PCTheme.borderSubtle, lineWidth: 1))

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button {
                    let finalName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !finalName.isEmpty else { return }
                    state.saveCustomPreset(name: finalName, category: category, tags: tags, description: desc)
                    dismiss()
                } label: {
                    Text("Save Preset")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(PCTheme.accentForeground)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 5)
                        .background(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? PCTheme.elevatedBg : PCTheme.accentWarm)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
        .background(PCTheme.panelBg)
    }
}
