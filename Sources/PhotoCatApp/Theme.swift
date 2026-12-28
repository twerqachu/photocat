import AppKit
import SwiftUI

enum PCTheme {
    // Darkroom neutral surfaces (color-neutral so photos judge accurately)
    static let canvasBg = Color(red: 0.063, green: 0.063, blue: 0.071)      // #101012
    static let stageBg = Color(red: 0.080, green: 0.080, blue: 0.092)       // #141417 photo mat
    static let panelBg = Color(red: 0.098, green: 0.098, blue: 0.110)       // #19191C
    static let cardBg = Color(red: 0.133, green: 0.133, blue: 0.153)        // #222227
    static let elevatedBg = Color(red: 0.173, green: 0.173, blue: 0.200)    // #2C2C33
    static let glassTint = Color(red: 0.090, green: 0.090, blue: 0.110).opacity(0.72)
    static let hoverBg = Color.white.opacity(0.07)
    static let borderSubtle = Color.white.opacity(0.08)
    static let borderStrong = Color.white.opacity(0.16)
    static let textPrimary = Color.white.opacity(0.93)
    static let textSecondary = Color.white.opacity(0.62)
    static let textMuted = Color.white.opacity(0.40)

    // Accents
    static let accentWarm = Color(red: 0.910, green: 0.659, blue: 0.286)    // #E8A849
    static let accentWarmSoft = Color(red: 0.910, green: 0.659, blue: 0.286).opacity(0.16)
    static let accentBlue = Color(red: 0.298, green: 0.651, blue: 1.000)    // #4CA6FF
    static let pickGreen = Color(red: 0.30, green: 0.80, blue: 0.45)
    static let rejectRed = Color(red: 0.92, green: 0.32, blue: 0.32)

    // Perceptual studio slider gradients
    static let tempGradient = LinearGradient(
        colors: [
            Color(red: 0.26, green: 0.56, blue: 0.96),
            Color(red: 0.72, green: 0.76, blue: 0.82),
            Color(red: 0.96, green: 0.78, blue: 0.28)
        ],
        startPoint: .leading,
        endPoint: .trailing
    )

    static let tintGradient = LinearGradient(
        colors: [
            Color(red: 0.28, green: 0.82, blue: 0.42),
            Color(red: 0.74, green: 0.74, blue: 0.76),
            Color(red: 0.90, green: 0.34, blue: 0.78)
        ],
        startPoint: .leading,
        endPoint: .trailing
    )

    static let hueSpectrum = LinearGradient(
        colors: [
            Color(red: 0.95, green: 0.28, blue: 0.28),
            Color(red: 0.96, green: 0.64, blue: 0.22),
            Color(red: 0.96, green: 0.88, blue: 0.28),
            Color(red: 0.30, green: 0.82, blue: 0.38),
            Color(red: 0.22, green: 0.82, blue: 0.84),
            Color(red: 0.30, green: 0.56, blue: 0.96),
            Color(red: 0.66, green: 0.38, blue: 0.96),
            Color(red: 0.95, green: 0.28, blue: 0.62),
            Color(red: 0.95, green: 0.28, blue: 0.28)
        ],
        startPoint: .leading,
        endPoint: .trailing
    )

    static let cyanRedGradient = LinearGradient(
        colors: [Color(red: 0.20, green: 0.78, blue: 0.86), Color(red: 0.52, green: 0.52, blue: 0.54), Color(red: 0.94, green: 0.30, blue: 0.28)],
        startPoint: .leading,
        endPoint: .trailing
    )

    static let magentaGreenGradient = LinearGradient(
        colors: [Color(red: 0.88, green: 0.30, blue: 0.78), Color(red: 0.52, green: 0.52, blue: 0.54), Color(red: 0.28, green: 0.82, blue: 0.42)],
        startPoint: .leading,
        endPoint: .trailing
    )

    static let yellowBlueGradient = LinearGradient(
        colors: [Color(red: 0.95, green: 0.82, blue: 0.24), Color(red: 0.52, green: 0.52, blue: 0.54), Color(red: 0.26, green: 0.54, blue: 0.96)],
        startPoint: .leading,
        endPoint: .trailing
    )
}

/// Crisp 1px structural hairline separator (cleaner than SwiftUI Divider on dark surfaces).
struct PCHairline: View {
    var vertical: Bool = false

    var body: some View {
        if vertical {
            Rectangle()
                .fill(PCTheme.borderSubtle)
                .frame(width: 1)
        } else {
            Rectangle()
                .fill(PCTheme.borderSubtle)
                .frame(height: 1)
        }
    }
}

/// Ref-counted pointing-hand hover cursor manager (prevents stack imbalance & flicker across adjacent buttons).
@MainActor
enum PointingHandCursorManager {
    private static var activeCount = 0

    static func enter() {
        activeCount += 1
        NSCursor.pointingHand.set()
    }

    static func exit() {
        activeCount = max(0, activeCount - 1)
        if activeCount == 0 {
            NSCursor.arrow.set()
        }
    }
}

struct PointingHandModifier: ViewModifier {
    var enabled: Bool
    @State private var isInside = false

    func body(content: Content) -> some View {
        content
            .onHover { hovering in
                if hovering && enabled {
                    if !isInside {
                        isInside = true
                        PointingHandCursorManager.enter()
                    }
                } else if isInside {
                    isInside = false
                    PointingHandCursorManager.exit()
                }
            }
            .onChange(of: enabled) { _, nowEnabled in
                if !nowEnabled && isInside {
                    isInside = false
                    PointingHandCursorManager.exit()
                }
            }
            .onDisappear {
                if isInside {
                    isInside = false
                    PointingHandCursorManager.exit()
                }
            }
    }
}

extension View {
    func pointingHand(_ enabled: Bool = true) -> some View {
        modifier(PointingHandModifier(enabled: enabled))
    }
}

/// Comfortable hoverable icon button with crisp active state.
struct PCIconButton: View {
    let icon: String
    var isActive: Bool = false
    var activeColor: Color = PCTheme.accentWarm
    var isDisabled: Bool = false
    var helpText: String = ""
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                .foregroundColor(
                    isDisabled ? PCTheme.textMuted.opacity(0.6) :
                    (isActive ? activeColor : (isHovering ? PCTheme.textPrimary : PCTheme.textSecondary))
                )
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isActive ? activeColor.opacity(0.16) : (isHovering && !isDisabled ? PCTheme.hoverBg : Color.clear))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .pointingHand(!isDisabled)
        .onHover { isHovering = $0 }
        .help(helpText)
    }
}

/// Studio-grade Luminar Neo slider with perceptual gradient tracks, fine ⌥ Option drag, hover feedback, and double-click reset.
struct StudioSlider: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var defaultValue: Double = 0
    var precision: Int = 0
    var suffix: String = ""
    var accentColor: Color = PCTheme.accentWarm
    var trackGradient: LinearGradient? = nil
    var onCommit: (() -> Void)? = nil

    @State private var isDragging = false
    @State private var isHovering = false
    @State private var dragStartValue: Double?
    @State private var dragStartX: CGFloat?

    private var normalized: Double {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return min(max((value - range.lowerBound) / span, 0), 1)
    }

    private var isBipolar: Bool {
        range.lowerBound < 0 && range.upperBound > 0
    }

    private var zeroNormalized: Double {
        guard isBipolar else { return 0 }
        return (-range.lowerBound) / (range.upperBound - range.lowerBound)
    }

    private var isModified: Bool {
        abs(value - defaultValue) > 0.005
    }

    private var formattedValue: String {
        if precision == 0 {
            let iv = Int(value.rounded())
            return "\(iv > 0 && isBipolar ? "+" : "")\(iv)\(suffix)"
        } else {
            let s = String(format: "%.\(precision)f", value)
            return "\(value > 0.005 && isBipolar ? "+" : "")\(s)\(suffix)"
        }
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                Text(label)
                    .font(.system(size: 11.5, weight: isModified ? .medium : .regular))
                    .foregroundColor(isModified || isHovering || isDragging ? PCTheme.textPrimary : PCTheme.textSecondary)
                    .lineLimit(1)
                Spacer()
                Text(formattedValue)
                    .font(.system(size: 11, weight: isModified ? .semibold : .regular, design: .monospaced))
                    .foregroundColor(isDragging ? accentColor : (isModified ? PCTheme.textPrimary : PCTheme.textMuted))
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                withAnimation(.easeOut(duration: 0.12)) {
                    value = defaultValue
                }
                onCommit?()
            }

            GeometryReader { geo in
                let w = max(geo.size.width, 1)
                let h = geo.size.height
                let midY = h / 2
                let thumbX = normalized * w
                let zeroX = zeroNormalized * w
                let trackH: CGFloat = (isHovering || isDragging) ? 4.0 : 3.0

                ZStack(alignment: .leading) {
                    // Track background (solid darkroom or perceptual gradient)
                    if let grad = trackGradient {
                        Capsule()
                            .fill(grad)
                            .opacity(isHovering || isDragging ? 0.92 : 0.72)
                            .frame(height: trackH)
                    } else {
                        Capsule()
                            .fill(Color.white.opacity(isHovering ? 0.20 : 0.14))
                            .frame(height: trackH)
                    }

                    // Center tick for bipolar sliders
                    if isBipolar {
                        Rectangle()
                            .fill(Color.white.opacity(trackGradient == nil ? 0.36 : 0.70))
                            .frame(width: 1, height: 9)
                            .position(x: zeroX, y: midY)
                    }

                    // Active fill (only for non-gradient sliders)
                    if trackGradient == nil {
                        let fillStart = min(isBipolar ? zeroX : 0, thumbX)
                        let fillWidth = max(0, abs(thumbX - (isBipolar ? zeroX : 0)))
                        Capsule()
                            .fill(accentColor.opacity(isDragging ? 1.0 : (isHovering ? 0.95 : 0.85)))
                            .frame(width: fillWidth, height: trackH)
                            .offset(x: fillStart)
                    }

                    // Subtle halo when dragging
                    if isDragging {
                        Circle()
                            .fill((trackGradient == nil ? accentColor : Color.white).opacity(0.24))
                            .frame(width: 20, height: 20)
                            .position(x: thumbX, y: midY)
                    }

                    // Thumb knob
                    Circle()
                        .fill(Color.white)
                        .frame(width: isDragging ? 13 : (isHovering ? 12 : 10.5),
                               height: isDragging ? 13 : (isHovering ? 12 : 10.5))
                        .overlay(
                            Circle()
                                .stroke(Color.black.opacity(0.28), lineWidth: 0.5)
                        )
                        .shadow(color: .black.opacity(0.5), radius: isDragging ? 3 : 2, y: 1)
                        .position(x: thumbX, y: midY)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { g in
                            let span = range.upperBound - range.lowerBound
                            if !isDragging {
                                isDragging = true
                                dragStartValue = value
                                dragStartX = g.location.x
                            }
                            let mods = NSEvent.modifierFlags
                            let fine = mods.contains(.option) || mods.contains(.shift)
                            var v: Double
                            if fine, let sVal = dragStartValue, let sX = dragStartX {
                                let delta = Double((g.location.x - sX) / w) * span * 0.25
                                v = min(max(sVal + delta, range.lowerBound), range.upperBound)
                            } else {
                                let t = min(max(g.location.x / w, 0), 1)
                                v = range.lowerBound + t * span
                                dragStartValue = v
                                dragStartX = g.location.x
                            }
                            if isBipolar && abs(v) < span * 0.014 {
                                v = 0
                            }
                            value = v
                        }
                        .onEnded { _ in
                            isDragging = false
                            dragStartValue = nil
                            dragStartX = nil
                            onCommit?()
                        }
                )
            }
            .frame(height: 16)
        }
        .padding(.vertical, 1.5)
        .onHover { isHovering = $0 }
        .help("Double-click to reset · Hold ⌥ for fine control")
        .contextMenu {
            Button("Reset \(label)") {
                value = defaultValue
                onCommit?()
            }
        }
    }
}

/// Collapsible Luminar Neo tool module card with left modified bar, hover feedback, eye toggle, and reset.
struct ToolCard<Content: View>: View {
    let icon: String
    let title: String
    let isModified: Bool
    let isEnabled: Bool
    @Binding var isExpanded: Bool
    let onToggleEnabled: () -> Void
    let onReset: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var isHoveringHeader = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                // Active/modified left accent indicator bar
                Rectangle()
                    .fill(isModified ? (isEnabled ? PCTheme.accentWarm : PCTheme.textMuted.opacity(0.5)) : Color.clear)
                    .frame(width: 2.5)

                HStack(spacing: 8) {
                    Image(systemName: icon)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(isEnabled ? (isModified ? PCTheme.accentWarm : PCTheme.textPrimary.opacity(0.88)) : PCTheme.textMuted)
                        .frame(width: 18)

                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(isEnabled ? PCTheme.textPrimary : PCTheme.textMuted)
                        .lineLimit(1)

                    Spacer()

                    if isModified || !isEnabled || isHoveringHeader {
                        if isModified {
                            Button(action: onReset) {
                                Image(systemName: "arrow.counterclockwise")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(isHoveringHeader ? PCTheme.accentWarm : PCTheme.textSecondary)
                                    .frame(width: 22, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("Reset \(title)")
                        }

                        if isModified || !isEnabled {
                            Button(action: onToggleEnabled) {
                                Image(systemName: isEnabled ? "eye.fill" : "eye.slash")
                                    .font(.system(size: 11))
                                    .foregroundColor(isEnabled ? PCTheme.textSecondary : PCTheme.accentWarm)
                                    .frame(width: 22, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(isEnabled ? "Disable \(title)" : "Enable \(title)")
                        }
                    }

                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(isHoveringHeader ? PCTheme.textSecondary : PCTheme.textMuted)
                        .frame(width: 12)
                }
                .padding(.leading, 9)
                .padding(.trailing, 10)
                .padding(.vertical, 8.5)
                .background(isHoveringHeader ? PCTheme.hoverBg : Color.clear)
                .contentShape(Rectangle())
                .onHover { isHoveringHeader = $0 }
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        isExpanded.toggle()
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)

            if isExpanded {
                PCHairline()
                VStack(spacing: 8) {
                    content()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .opacity(isEnabled ? 1.0 : 0.42)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(PCTheme.cardBg)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isExpanded ? PCTheme.borderStrong : (isHoveringHeader ? Color.white.opacity(0.12) : PCTheme.borderSubtle), lineWidth: 1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .inset(by: 1)
                .stroke(Color.white.opacity(0.05), lineWidth: 0.5)
        )
    }
}

// MARK: - Command-Hold Shortcut Highlighting

@MainActor
final class ShortcutHintState: ObservableObject {
    @Published var isShowing = false

    private var flagsMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var showWork: DispatchWorkItem?
    private var isMonitoring = false

    func startMonitoring() {
        guard !isMonitoring else { return }
        isMonitoring = true

        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            let type = event.type
            let hasCmd = type == .flagsChanged ? event.modifierFlags.contains(.command) : false
            MainActor.assumeIsolated {
                guard let self else { return }
                if type == .flagsChanged {
                    self.handleFlagsChanged(commandPressed: hasCmd)
                } else if type == .keyDown {
                    self.handleKeyDown()
                }
            }
            return event
        }

        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.hideImmediately()
            }
        }
    }

    func handleFlagsChanged(commandPressed: Bool, delay: TimeInterval = 0.16) {
        if commandPressed {
            guard !isShowing, showWork == nil else { return }
            if delay <= 0 {
                withAnimation(.easeOut(duration: 0.12)) {
                    isShowing = true
                }
            } else {
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.showWork = nil
                    withAnimation(.easeOut(duration: 0.12)) {
                        self.isShowing = true
                    }
                }
                showWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            }
        } else {
            showWork?.cancel()
            showWork = nil
            if isShowing {
                withAnimation(.easeOut(duration: 0.10)) {
                    isShowing = false
                }
            }
        }
    }

    func handleKeyDown() {
        showWork?.cancel()
        showWork = nil
    }

    func hideImmediately() {
        showWork?.cancel()
        showWork = nil
        if isShowing {
            isShowing = false
        }
    }

    deinit {
        if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        showWork?.cancel()
    }
}

struct ShortcutKeycapBadge: View {
    let keys: String

    var body: some View {
        Text(keys)
            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
            .foregroundColor(PCTheme.accentWarm)
            .padding(.horizontal, 4)
            .padding(.vertical, 1.5)
            .background(Color.black.opacity(0.92))
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(PCTheme.accentWarm.opacity(0.75), lineWidth: 0.75))
            .shadow(color: .black.opacity(0.65), radius: 3, y: 1)
            .fixedSize()
            .allowsHitTesting(false)
    }
}

private struct ShortcutHintModifier: ViewModifier {
    @EnvironmentObject var hints: ShortcutHintState
    let keys: String
    let alignment: Alignment
    let x: CGFloat
    let y: CGFloat

    func body(content: Content) -> some View {
        content
            .overlay(alignment: alignment) {
                if hints.isShowing {
                    ShortcutKeycapBadge(keys: keys)
                        .offset(x: x, y: y)
                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                        .zIndex(100)
                }
            }
    }
}

extension View {
    func shortcutHint(_ keys: String, alignment: Alignment = .topTrailing, x: CGFloat = 4, y: CGFloat = -6) -> some View {
        modifier(ShortcutHintModifier(keys: keys, alignment: alignment, x: x, y: y))
    }
}

struct FloatingShortcutBar: View {
    @EnvironmentObject var hints: ShortcutHintState
    let mode: WorkspaceMode
    let hasFilmstrip: Bool
    var hasBottomHUD: Bool = false

    private var bottomPadding: CGFloat {
        if mode == .catalog {
            return hasBottomHUD ? 66 : 18
        }
        return hasFilmstrip ? 154 : 68
    }

    private var entries: [(String, String)] {
        var list: [(String, String)] = [
            ("← →", "Photo"),
            ("0–5", "Rate"),
            ("P", "Pick"),
            ("X", "Reject"),
            ("F", "Fav")
        ]
        if mode != .catalog {
            list.append(contentsOf: [
                ("↑ ↓", "Filter"),
                ("⌥W", "WB"),
                ("⇧⌘A", "AI"),
                ("⌥⌘M", "Match EV"),
                ("⌘+ / -", "Zoom")
            ])
        }
        return list
    }

    var body: some View {
        if hints.isShowing {
            HStack(spacing: 10) {
                ForEach(entries, id: \.0) { keys, label in
                    HStack(spacing: 4) {
                        ShortcutKeycapBadge(keys: keys)
                        Text(label)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(PCTheme.textSecondary)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial)
            .background(Color.black.opacity(0.68))
            .clipShape(Capsule())
            .overlay(Capsule().stroke(PCTheme.accentWarm.opacity(0.45), lineWidth: 1))
            .shadow(color: .black.opacity(0.6), radius: 14, y: 4)
            .padding(.bottom, bottomPadding)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .allowsHitTesting(false)
        }
    }
}
