import AppKit
import SwiftUI

private struct HoldCompareEyeButton: View {
    @ObservedObject var displayStore: RenderDisplayStore

    var body: some View {
        Image(systemName: "eye")
            .font(.system(size: 12))
            .foregroundColor(displayStore.holdCompareOriginal ? PCTheme.accentWarm : PCTheme.textSecondary)
            .frame(width: 26, height: 26)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(displayStore.holdCompareOriginal ? PCTheme.accentWarmSoft : Color.clear)
            )
            .help("Hold to View Original")
            .onLongPressGesture(minimumDuration: 0, maximumDistance: 20, pressing: { pressing in
                displayStore.holdCompareOriginal = pressing
            }, perform: {})
    }
}

private struct WindowHeaderDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.titleVisibility = .hidden
            window?.titlebarAppearsTransparent = true
            window?.isMovableByWindowBackground = false
            window?.backgroundColor = PCThemeStore.shared.palette.canvasNSColor
        }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                window?.performZoom(nil)
            } else {
                window?.performDrag(with: event)
            }
        }
    }

    func makeNSView(context: Context) -> DragView {
        DragView()
    }

    func updateNSView(_ nsView: DragView, context: Context) {}
}

struct TopToolbarView: View {
    @EnvironmentObject var state: AppState

    private var hasActiveOverlayOption: Bool {
        state.showClippingOverlay || state.showFocusMask || state.isCompareMode
    }

    var body: some View {
        ZStack {
            WindowHeaderDragArea()

            HStack(spacing: 6) {
                // Left: Sidebar toggle (always available) + Back to Grid (when viewing photo) + AI Magic
                PCIconButton(
                    icon: "sidebar.left",
                    isActive: state.showSidebar,
                    helpText: "Toggle Sidebar (⌥⌘S)"
                ) {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        state.showSidebar.toggle()
                    }
                }
                .shortcutHint("⌥⌘S", alignment: .bottom, x: 0, y: 11)
                .padding(.leading, 78)

                if state.mode != .catalog {
                    Button {
                        PCHaptics.tap()
                        state.mode = .catalog
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("Grid")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundColor(PCTheme.textPrimary)
                        .padding(.horizontal, 8)
                        .frame(height: 25)
                        .background(RoundedRectangle(cornerRadius: 6).fill(PCTheme.cardBg))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(PCTheme.borderSubtle, lineWidth: 1))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .pointingHand()
                    .help("Back to Grid (Esc)")
                    .shortcutHint("Esc", alignment: .bottom, x: 0, y: 11)
                }

                ToolbarAIMagicButton(batchProgress: state.batchProgress) {
                    PCHaptics.tap()
                    state.showAIMagicSheet = true
                }
                .shortcutHint("⇧⌘M", alignment: .bottom, x: 0, y: 11)

                Spacer()

                // Right: Minimal contextual controls + Right panel toggle + Export
                HStack(spacing: 4) {
                    if state.mode != .catalog {
                        PCIconButton(
                            icon: "arrow.uturn.backward",
                            isDisabled: !state.canUndo,
                            helpText: "Undo (⌘Z)"
                        ) {
                            state.undo()
                        }
                        .shortcutHint("⌘Z", alignment: .bottom, x: -2, y: 11)

                        PCIconButton(
                            icon: "arrow.uturn.forward",
                            isDisabled: !state.canRedo,
                            helpText: "Redo (⇧⌘Z)"
                        ) {
                            state.redo()
                        }
                        .shortcutHint("⇧⌘Z", alignment: .bottom, x: 2, y: 11)

                        PCHairline(vertical: true)
                            .frame(height: 14)
                            .padding(.horizontal, 2)

                        PCIconButton(
                            icon: "square.split.2x1",
                            isActive: state.showBeforeAfterSplit,
                            helpText: "Before / After Split (\\)"
                        ) {
                            state.showBeforeAfterSplit.toggle()
                        }
                        .shortcutHint("\\", alignment: .bottom, x: 0, y: 11)

                        HoldCompareEyeButton(displayStore: state.displayStore)

                        Button {
                            state.hdrDisplayEnabled.toggle()
                        } label: {
                            Text("HDR")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(state.hdrDisplayEnabled ? PCTheme.accentForeground : PCTheme.textSecondary)
                                .padding(.horizontal, 6)
                                .frame(height: 22)
                                .background(
                                    RoundedRectangle(cornerRadius: 5)
                                        .fill(state.hdrDisplayEnabled ? PCTheme.accentWarm : Color.clear)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5)
                                        .strokeBorder(state.hdrDisplayEnabled ? PCTheme.accentWarm : PCTheme.borderSubtle, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                        .pointingHand()
                        .help("Toggle HDR / EDR Display")

                        // Consolidated View Options menu
                        Menu {
                            Toggle("Clipping Overlay (J)", isOn: $state.showClippingOverlay)
                            Toggle("Focus Mask (⌥F)", isOn: $state.showFocusMask)
                            Button {
                                state.toggleCompareMode()
                            } label: {
                                Label(
                                    state.isCompareMode ? "Exit Compare (C)" : "Compare Side-by-Side (C)",
                                    systemImage: "rectangle.split.2x1"
                                )
                            }
                            Divider()
                            Button {
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    state.showFilmstrip.toggle()
                                }
                            } label: {
                                Label(
                                    state.showFilmstrip ? "Hide Filmstrip (⇧⌘F)" : "Show Filmstrip (⇧⌘F)",
                                    systemImage: "rectangle.bottomthird.inset.filled"
                                )
                            }
                        } label: {
                            ZStack(alignment: .topTrailing) {
                                Image(systemName: "ellipsis.circle")
                                    .font(.system(size: 12.5))
                                    .foregroundColor(hasActiveOverlayOption ? PCTheme.accentWarm : PCTheme.textSecondary)
                                    .frame(width: 26, height: 26)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6)
                                            .fill(hasActiveOverlayOption ? PCTheme.accentWarmSoft : Color.clear)
                                    )
                                if hasActiveOverlayOption {
                                    Circle()
                                        .fill(PCTheme.accentWarm)
                                        .frame(width: 5, height: 5)
                                        .offset(x: -3, y: 3)
                                }
                            }
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .pointingHand()
                        .help("View Options (Clipping, Focus Mask, Compare, Filmstrip)")

                        ToolbarZoomMenu(viewport: state.viewport)
                            .shortcutHint("⌘0", alignment: .bottom, x: 0, y: 11)
                    }

                    PCIconButton(
                        icon: "sidebar.right",
                        isActive: state.showInspector,
                        helpText: "Toggle Right Panel (⌥⌘I)"
                    ) {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            state.showInspector.toggle()
                        }
                    }
                    .shortcutHint("⌥⌘I", alignment: .bottom, x: 0, y: 11)

                    PCIconButton(
                        icon: "gearshape",
                        isActive: state.showSettingsPopover,
                        helpText: "Settings (⌘,)"
                    ) {
                        state.showSettingsPopover.toggle()
                    }
                    .shortcutHint("⌘,", alignment: .bottom, x: 0, y: 11)
                    .popover(isPresented: $state.showSettingsPopover, arrowEdge: .bottom) {
                        SettingsPopoverView()
                            .environmentObject(state)
                    }

                    ToolbarExportButton(isDisabled: state.activePhoto == nil) {
                        state.showExportSheet = true
                    }
                    .shortcutHint("⌘E", alignment: .bottom, x: 0, y: 11)
                    .padding(.leading, 2)
                }
                .padding(.trailing, 10)
            }

            // Centered subtle context title (no Catalog/Edit mode switcher)
            HStack(spacing: 6) {
                if state.mode == .catalog {
                    Text(state.activeView.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(PCTheme.textPrimary)
                        .lineLimit(1)
                    Text("\(state.photos.count)")
                        .font(.system(size: 10.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundColor(PCTheme.textMuted)
                } else if let photo = state.activePhoto {
                    let navList = state.filmstripPhotos.isEmpty ? state.photos : state.filmstripPhotos
                    let idx = navList.firstIndex(where: { $0.id == photo.id })
                    Text(photo.filename)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(PCTheme.textPrimary)
                        .lineLimit(1)
                    if photo.isRaw {
                        Text(photo.formatName)
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(PCTheme.accentForeground)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(PCTheme.accentWarm.opacity(0.9))
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                    }
                    if let idx {
                        Text("\(idx + 1) / \(navList.count)")
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundColor(PCTheme.textMuted)
                    }
                }
            }
            .allowsHitTesting(false)
        }
        .frame(height: 38)
        .background(PCTheme.panelBg)
    }
}

private struct ToolbarAIMagicButton: View {
    @ObservedObject var batchProgress: BatchProgressState
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if batchProgress.aiMagicRunning {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.68)
                        .frame(width: 12, height: 12)
                    Text(batchProgress.aiMagicTotal > 0 ? "\(batchProgress.aiMagicProgress)/\(batchProgress.aiMagicTotal)" : "AI...")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                } else {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10.5, weight: .bold))
                    Text("AI Magic")
                        .font(.system(size: 11.5, weight: .semibold))
                }
            }
            .foregroundColor(PCTheme.accentForeground)
            .padding(.horizontal, 10)
            .frame(height: 25)
            .background(
                Capsule()
                    .fill(isHovering ? PCTheme.accentWarm.opacity(0.92) : PCTheme.accentWarm)
                    .shadow(color: PCTheme.accentWarm.opacity(isHovering ? 0.42 : 0.24), radius: 5, y: 1)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .pointingHand()
        .onHover { isHovering = $0 }
        .help("AI Magic: Enhance & recommend Keep/Remove for all photos (⇧⌘M)")
    }
}

private struct ToolbarExportButton: View {
    let isDisabled: Bool
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button {
            PCHaptics.tap()
            action()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 10.5, weight: .semibold))
                Text("Export")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundColor(isDisabled ? PCTheme.textMuted : .white)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isDisabled ? PCTheme.elevatedBg : (isHovering ? PCTheme.accentBlue.opacity(0.88) : PCTheme.accentBlue))
            )
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { isHovering = $0 }
        .help("Export (⌘E)")
    }
}

private struct ToolbarZoomMenu: View {
    @ObservedObject var viewport: CanvasViewport

    var body: some View {
        Menu {
            Button("Fit (⌘0)") { PCHaptics.alignment(); viewport.resetZoom() }
            Divider()
            Button("40%") { PCHaptics.level(); viewport.setZoom(0.4) }
            Button("50%") { PCHaptics.level(); viewport.setZoom(0.5) }
            Button("75%") { PCHaptics.level(); viewport.setZoom(0.75) }
            Divider()
            Button("150%") { PCHaptics.level(); viewport.setZoom(1.5) }
            Button("200%") { PCHaptics.level(); viewport.setZoom(2.0) }
            Button("400%") { PCHaptics.level(); viewport.setZoom(4.0) }
            Button("800%") { PCHaptics.level(); viewport.setZoom(8.0) }
            Button("1200%") { PCHaptics.level(); viewport.setZoom(12.0) }
            Button("1600%") { PCHaptics.level(); viewport.setZoom(16.0) }
            Button("2400%") { PCHaptics.level(); viewport.setZoom(24.0) }
            Button("3200%") { PCHaptics.level(); viewport.setZoom(32.0) }
            Button("6400%") { PCHaptics.level(); viewport.setZoom(64.0) }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10.5))
                Text(viewport.formattedZoomLabel)
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
            }
            .foregroundColor(!viewport.isFit ? PCTheme.accentWarm : PCTheme.textSecondary)
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(!viewport.isFit ? PCTheme.accentWarmSoft : PCTheme.cardBg.opacity(0.6))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(!viewport.isFit ? PCTheme.accentWarm.opacity(0.35) : PCTheme.borderSubtle, lineWidth: 1)
            )
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }
}
