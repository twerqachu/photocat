import AppKit
import SwiftUI

private struct WindowHeaderDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.titleVisibility = .hidden
            window?.titlebarAppearsTransparent = true
            window?.isMovableByWindowBackground = false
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

    private func modeIcon(_ m: WorkspaceMode) -> String {
        switch m {
        case .catalog: return "square.grid.2x2"
        case .edit: return "slider.horizontal.3"
        }
    }

    var body: some View {
        ZStack {
            WindowHeaderDragArea()

            HStack(spacing: 8) {
                if state.mode == .catalog {
                    PCIconButton(
                        icon: "sidebar.left",
                        isActive: state.showSidebar,
                        helpText: "Sidebar (⌥⌘S)"
                    ) {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            state.showSidebar.toggle()
                        }
                    }
                    .shortcutHint("⌥⌘S", alignment: .bottom, x: 0, y: 11)
                    .padding(.leading, 78)
                }

                Spacer()

                HStack(spacing: 4) {
                    if state.mode != .catalog {
                        // History pill tray
                        HStack(spacing: 2) {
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
                            .shortcutHint("⇧⌘Z", alignment: .bottom, x: 3, y: 11)
                        }
                        .padding(2)
                        .background(RoundedRectangle(cornerRadius: 7).fill(PCTheme.cardBg.opacity(0.75)))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(PCTheme.borderSubtle, lineWidth: 1))

                        // Canvas overlays pill tray
                        HStack(spacing: 1) {
                            PCIconButton(
                                icon: "square.split.2x1",
                                isActive: state.showBeforeAfterSplit,
                                helpText: "Before / After Split (\\)"
                            ) {
                                state.showBeforeAfterSplit.toggle()
                            }
                            .shortcutHint("\\", alignment: .bottom, x: 0, y: 11)

                            Image(systemName: "eye")
                                .font(.system(size: 12))
                                .foregroundColor(state.holdCompareOriginal ? PCTheme.accentWarm : PCTheme.textSecondary)
                                .frame(width: 26, height: 26)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(state.holdCompareOriginal ? PCTheme.accentWarmSoft : Color.clear)
                                )
                                .help("Hold to View Original")
                                .onLongPressGesture(minimumDuration: 0, maximumDistance: 20, pressing: { pressing in
                                    state.holdCompareOriginal = pressing
                                }, perform: {})

                            PCIconButton(
                                icon: "circle.lefthalf.filled",
                                isActive: state.showClippingOverlay,
                                activeColor: PCTheme.accentBlue,
                                helpText: "Toggle Clipping Indicator (J)"
                            ) {
                                state.showClippingOverlay.toggle()
                            }
                            .shortcutHint("J", alignment: .bottom, x: 0, y: 11)

                            PCIconButton(
                                icon: "scope",
                                isActive: state.showFocusMask,
                                activeColor: Color(red: 0.16, green: 0.90, blue: 0.48),
                                helpText: "Toggle Focus Mask (⌥F)"
                            ) {
                                state.showFocusMask.toggle()
                            }
                            .shortcutHint("⌥F", alignment: .bottom, x: 0, y: 11)

                            PCIconButton(
                                icon: "rectangle.split.2x1",
                                isActive: state.isCompareMode,
                                activeColor: PCTheme.accentWarm,
                                helpText: "Compare Side-by-Side (C)"
                            ) {
                                state.toggleCompareMode()
                            }
                            .shortcutHint("C", alignment: .bottom, x: 0, y: 11)

                            PCIconButton(
                                icon: "rectangle.bottomthird.inset.filled",
                                isActive: state.showFilmstrip,
                                helpText: "Toggle Filmstrip (⇧⌘F)"
                            ) {
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    state.showFilmstrip.toggle()
                                }
                            }
                            .shortcutHint("⇧⌘F", alignment: .bottom, x: 0, y: 11)
                        }
                        .padding(2)
                        .background(RoundedRectangle(cornerRadius: 7).fill(PCTheme.cardBg.opacity(0.75)))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(PCTheme.borderSubtle, lineWidth: 1))
                        .padding(.horizontal, 2)

                        ToolbarZoomMenu(viewport: state.viewport)
                            .shortcutHint("⌘0", alignment: .bottom, x: 0, y: 11)
                    } else {
                        PCIconButton(
                            icon: "sidebar.right",
                            isActive: state.showInspector,
                            helpText: "Toggle Inspector"
                        ) {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                state.showInspector.toggle()
                            }
                        }
                    }

                    ToolbarExportButton(isDisabled: state.activePhoto == nil) {
                        state.showExportSheet = true
                    }
                    .shortcutHint("⌘E", alignment: .bottom, x: 0, y: 11)
                    .padding(.leading, 4)
                }
                .padding(.trailing, 10)
            }

            // Centered Mode Switcher (Catalog | Presets | Edit)
            HStack(spacing: 2) {
                ForEach(WorkspaceMode.allCases) { m in
                    ModeSegmentButton(
                        title: m.rawValue,
                        icon: modeIcon(m),
                        isActive: state.mode == m
                    ) {
                        if m != .catalog {
                            state.ensureActivePhotoLoaded()
                        }
                        state.mode = m
                    }
                    .shortcutHint(
                        m == .catalog ? "⌘1" : "⌘2",
                        alignment: .bottom,
                        x: 0,
                        y: 11
                    )
                }
            }
            .padding(2.5)
            .background(RoundedRectangle(cornerRadius: 8).fill(PCTheme.cardBg))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(PCTheme.borderSubtle, lineWidth: 1))
            .fixedSize()
        }
        .frame(height: 38)
        .background(PCTheme.panelBg)
    }
}

private struct ToolbarExportButton: View {
    let isDisabled: Bool
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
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
            Button("Fit (⌘0)") { viewport.resetZoom() }
            Divider()
            Button("150%") { viewport.setZoom(1.5) }
            Button("200%") { viewport.setZoom(2.0) }
            Button("400%") { viewport.setZoom(4.0) }
            Button("800%") { viewport.setZoom(8.0) }
            Button("1200%") { viewport.setZoom(12.0) }
            Button("1600%") { viewport.setZoom(16.0) }
            Button("2400%") { viewport.setZoom(24.0) }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10.5))
                Text(viewport.scale <= 1.01 ? "Fit" : "\(Int((viewport.scale * 100).rounded()))%")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
            }
            .foregroundColor(viewport.scale > 1.01 ? PCTheme.accentWarm : PCTheme.textSecondary)
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(viewport.scale > 1.01 ? PCTheme.accentWarmSoft : PCTheme.cardBg.opacity(0.6))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(viewport.scale > 1.01 ? PCTheme.accentWarm.opacity(0.35) : PCTheme.borderSubtle, lineWidth: 1)
            )
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }
}

private struct ModeSegmentButton: View {
    let title: String
    let icon: String
    let isActive: Bool
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: isActive ? .semibold : .regular))
                Text(title)
                    .font(.system(size: 12, weight: isActive ? .semibold : .medium))
            }
            .foregroundColor(isActive ? .black : (isHovering ? PCTheme.textPrimary : PCTheme.textSecondary))
            .padding(.horizontal, 12)
            .padding(.vertical, 4.5)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isActive ? PCTheme.accentWarm : (isHovering ? PCTheme.hoverBg : Color.clear))
                    .shadow(color: isActive ? PCTheme.accentWarm.opacity(0.32) : .clear, radius: 5, y: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHand()
        .onHover { isHovering = $0 }
    }
}
