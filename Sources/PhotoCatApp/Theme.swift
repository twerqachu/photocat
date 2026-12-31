import AppKit
import Observation
import QuartzCore
import SwiftUI

/// Native macOS Force Touch trackpad haptic feedback helper.
@MainActor
enum PCHaptics {
    private static let enabledKey = "photocat.hapticsEnabled"
    private static var lastDetentTime: CFTimeInterval = 0
    private static var lastScrollTickTime: CFTimeInterval = 0
    private static var lastSliderTickTime: CFTimeInterval = 0
    private static var lastBoundaryTime: CFTimeInterval = 0
    private static var lastEffectTime: CFTimeInterval = 0

    static var isEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: enabledKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: enabledKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: enabledKey)
        }
    }

    static func alignment() {
        guard isEnabled else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    static func tap() {
        guard isEnabled else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
    }

    static func level() {
        guard isEnabled else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    }

    /// Rate-limited alignment tick for continuous drags crossing a snap detent.
    static func detent() {
        guard isEnabled else { return }
        let now = CACurrentMediaTime()
        guard now - lastDetentTime >= 0.08 else { return }
        lastDetentTime = now
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    /// Rate-limited generic tick for trackpad/wheel scrolling and card scrubbing.
    static func scrollTick(minInterval: CFTimeInterval = 0.055) {
        guard isEnabled else { return }
        let now = CACurrentMediaTime()
        guard now - lastScrollTickTime >= minInterval else { return }
        lastScrollTickTime = now
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
    }

    /// Crisp rate-limited mechanical dial micro-tick during slider drags.
    static func sliderTick(minInterval: CFTimeInterval = 0.042) {
        guard isEnabled else { return }
        let now = CACurrentMediaTime()
        guard now - lastSliderTickTime >= minInterval else { return }
        lastSliderTickTime = now
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
    }

    /// Rate-limited bump when hitting slider endpoints, zoom limits, or pan edges.
    static func boundaryBump(minInterval: CFTimeInterval = 0.16) {
        guard isEnabled else { return }
        let now = CACurrentMediaTime()
        guard now - lastBoundaryTime >= minInterval else { return }
        lastBoundaryTime = now
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    }

    /// Tactile pulse when an effect / Metal filter wash starts sweeping across the photo.
    static func effectPulse(minInterval: CFTimeInterval = 0.08) {
        guard isEnabled else { return }
        let now = CACurrentMediaTime()
        guard now - lastEffectTime >= minInterval else { return }
        lastEffectTime = now
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    }

    /// Subtle settle click when an effect / Metal filter wash finishes.
    static func effectSettle(minInterval: CFTimeInterval = 0.08) {
        guard isEnabled else { return }
        let now = CACurrentMediaTime()
        guard now - lastEffectTime >= minInterval else { return }
        lastEffectTime = now
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }
}

struct PCThemePalette: Equatable {
    let canvasRGB: (Double, Double, Double)
    let stageRGB: (Double, Double, Double)
    let panelRGB: (Double, Double, Double)
    let cardRGB: (Double, Double, Double)
    let elevatedRGB: (Double, Double, Double)
    let glassRGB: (Double, Double, Double)
    let glassOpacity: Double
    let accentWarmRGB: (Double, Double, Double)
    let accentForegroundIsWhite: Bool
    let accentBlueRGB: (Double, Double, Double)
    let pickGreenRGB: (Double, Double, Double)
    let rejectRedRGB: (Double, Double, Double)

    var canvasBg: Color { Color(red: canvasRGB.0, green: canvasRGB.1, blue: canvasRGB.2) }
    var stageBg: Color { Color(red: stageRGB.0, green: stageRGB.1, blue: stageRGB.2) }
    var panelBg: Color { Color(red: panelRGB.0, green: panelRGB.1, blue: panelRGB.2) }
    var cardBg: Color { Color(red: cardRGB.0, green: cardRGB.1, blue: cardRGB.2) }
    var elevatedBg: Color { Color(red: elevatedRGB.0, green: elevatedRGB.1, blue: elevatedRGB.2) }
    var glassTint: Color { Color(red: glassRGB.0, green: glassRGB.1, blue: glassRGB.2).opacity(glassOpacity) }
    var accentWarm: Color { Color(red: accentWarmRGB.0, green: accentWarmRGB.1, blue: accentWarmRGB.2) }
    var accentWarmSoft: Color { accentWarm.opacity(0.16) }
    var accentForeground: Color { accentForegroundIsWhite ? .white : .black }
    var accentBlue: Color { Color(red: accentBlueRGB.0, green: accentBlueRGB.1, blue: accentBlueRGB.2) }
    var pickGreen: Color { Color(red: pickGreenRGB.0, green: pickGreenRGB.1, blue: pickGreenRGB.2) }
    var rejectRed: Color { Color(red: rejectRedRGB.0, green: rejectRedRGB.1, blue: rejectRedRGB.2) }

    var canvasNSColor: NSColor {
        NSColor(srgbRed: canvasRGB.0, green: canvasRGB.1, blue: canvasRGB.2, alpha: 1.0)
    }

    static func == (lhs: PCThemePalette, rhs: PCThemePalette) -> Bool {
        lhs.canvasRGB == rhs.canvasRGB
            && lhs.stageRGB == rhs.stageRGB
            && lhs.panelRGB == rhs.panelRGB
            && lhs.cardRGB == rhs.cardRGB
            && lhs.elevatedRGB == rhs.elevatedRGB
            && lhs.glassRGB == rhs.glassRGB
            && lhs.glassOpacity == rhs.glassOpacity
            && lhs.accentWarmRGB == rhs.accentWarmRGB
            && lhs.accentForegroundIsWhite == rhs.accentForegroundIsWhite
            && lhs.accentBlueRGB == rhs.accentBlueRGB
            && lhs.pickGreenRGB == rhs.pickGreenRGB
            && lhs.rejectRedRGB == rhs.rejectRedRGB
    }
}

enum PCColorScheme: String, CaseIterable, Identifiable, Sendable {
    case obsidianBrass
    case appleProGraphite
    case studioSafelight
    case classicDarkroom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .obsidianBrass: return "Obsidian Brass"
        case .appleProGraphite: return "Apple Pro Graphite"
        case .studioSafelight: return "Studio Safelight"
        case .classicDarkroom: return "Darkroom Classic"
        }
    }

    var subtitle: String {
        switch self {
        case .obsidianBrass: return "Leica · Neutral Charcoal & Brass"
        case .appleProGraphite: return "Final Cut · Native macOS Graphite"
        case .studioSafelight: return "Capture One · Neutral Gray & Safelight"
        case .classicDarkroom: return "Original Cool Slate & Amber"
        }
    }

    var palette: PCThemePalette {
        switch self {
        case .obsidianBrass:
            return PCThemePalette(
                canvasRGB: (0.059, 0.059, 0.059),       // #0F0F0F
                stageRGB: (0.086, 0.086, 0.086),        // #161616
                panelRGB: (0.110, 0.110, 0.114),        // #1C1C1D
                cardRGB: (0.141, 0.141, 0.149),         // #242426
                elevatedRGB: (0.180, 0.180, 0.188),     // #2E2E30
                glassRGB: (0.098, 0.098, 0.102),
                glassOpacity: 0.76,
                accentWarmRGB: (0.831, 0.639, 0.349),   // #D4A359
                accentForegroundIsWhite: false,
                accentBlueRGB: (0.369, 0.620, 1.000),   // #5E9EFF
                pickGreenRGB: (0.204, 0.780, 0.349),    // #34C759
                rejectRedRGB: (1.000, 0.271, 0.227)     // #FF453A
            )
        case .appleProGraphite:
            return PCThemePalette(
                canvasRGB: (0.078, 0.078, 0.078),       // #141414
                stageRGB: (0.118, 0.118, 0.118),        // #1E1E1E
                panelRGB: (0.137, 0.137, 0.145),        // #232325
                cardRGB: (0.173, 0.173, 0.180),         // #2C2C2E
                elevatedRGB: (0.227, 0.227, 0.235),     // #3A3A3C
                glassRGB: (0.137, 0.137, 0.145),
                glassOpacity: 0.78,
                accentWarmRGB: (0.039, 0.518, 1.000),   // #0A84FF
                accentForegroundIsWhite: true,
                accentBlueRGB: (0.204, 0.471, 0.965),   // #3478F6
                pickGreenRGB: (0.188, 0.820, 0.345),    // #30D158
                rejectRedRGB: (1.000, 0.271, 0.227)     // #FF453A
            )
        case .studioSafelight:
            return PCThemePalette(
                canvasRGB: (0.102, 0.102, 0.102),       // #1A1A1A
                stageRGB: (0.149, 0.149, 0.149),        // #262626
                panelRGB: (0.118, 0.118, 0.118),        // #1E1E1E
                cardRGB: (0.165, 0.165, 0.165),         // #2A2A2A
                elevatedRGB: (0.212, 0.212, 0.212),     // #363636
                glassRGB: (0.118, 0.118, 0.118),
                glassOpacity: 0.78,
                accentWarmRGB: (0.851, 0.365, 0.282),   // #D95D48
                accentForegroundIsWhite: true,
                accentBlueRGB: (0.302, 0.651, 1.000),   // #4DA6FF
                pickGreenRGB: (0.196, 0.843, 0.294),    // #32D74B
                rejectRedRGB: (1.000, 0.271, 0.227)     // #FF453A
            )
        case .classicDarkroom:
            return PCThemePalette(
                canvasRGB: (0.063, 0.063, 0.071),       // #101012
                stageRGB: (0.080, 0.080, 0.092),        // #141417
                panelRGB: (0.098, 0.098, 0.110),        // #19191C
                cardRGB: (0.133, 0.133, 0.153),         // #222227
                elevatedRGB: (0.173, 0.173, 0.200),     // #2C2C33
                glassRGB: (0.090, 0.090, 0.110),
                glassOpacity: 0.72,
                accentWarmRGB: (0.910, 0.659, 0.286),   // #E8A849
                accentForegroundIsWhite: false,
                accentBlueRGB: (0.298, 0.651, 1.000),   // #4CA6FF
                pickGreenRGB: (0.30, 0.80, 0.45),
                rejectRedRGB: (0.92, 0.32, 0.32)
            )
        }
    }
}

@Observable
final class PCThemeStore {
    static let userDefaultsKey = "photocat.colorScheme"
    static let shared = PCThemeStore()

    var scheme: PCColorScheme
    var palette: PCThemePalette

    init() {
        let initial: PCColorScheme
        if let raw = UserDefaults.standard.string(forKey: Self.userDefaultsKey),
           let parsed = PCColorScheme(rawValue: raw) {
            initial = parsed
        } else {
            initial = .obsidianBrass
        }
        self.scheme = initial
        self.palette = initial.palette
    }

    func select(_ newScheme: PCColorScheme, persist: Bool = true) {
        scheme = newScheme
        palette = newScheme.palette
        if persist {
            UserDefaults.standard.set(newScheme.rawValue, forKey: Self.userDefaultsKey)
        }
        let bg = newScheme.palette.canvasNSColor
        if NSApp != nil {
            DispatchQueue.main.async {
                NSApp?.windows.forEach { $0.backgroundColor = bg }
            }
        }
    }
}

enum PCTheme {
    // Live-switchable darkroom surfaces (color-neutral so photos judge accurately)
    static var canvasBg: Color { PCThemeStore.shared.palette.canvasBg }
    static var stageBg: Color { PCThemeStore.shared.palette.stageBg }
    static var panelBg: Color { PCThemeStore.shared.palette.panelBg }
    static var cardBg: Color { PCThemeStore.shared.palette.cardBg }
    static var elevatedBg: Color { PCThemeStore.shared.palette.elevatedBg }
    static var glassTint: Color { PCThemeStore.shared.palette.glassTint }
    static let hoverBg = Color.white.opacity(0.07)
    static let borderSubtle = Color.white.opacity(0.08)
    static let borderStrong = Color.white.opacity(0.16)
    static let textPrimary = Color.white.opacity(0.93)
    static let textSecondary = Color.white.opacity(0.62)
    static let textMuted = Color.white.opacity(0.52)  // 4.5:1 or better on every panel colour above

    // Live-switchable accents
    static var accentWarm: Color { PCThemeStore.shared.palette.accentWarm }
    static var accentWarmSoft: Color { PCThemeStore.shared.palette.accentWarmSoft }
    static var accentForeground: Color { PCThemeStore.shared.palette.accentForeground }
    static var accentBlue: Color { PCThemeStore.shared.palette.accentBlue }
    static var pickGreen: Color { PCThemeStore.shared.palette.pickGreen }
    static var rejectRed: Color { PCThemeStore.shared.palette.rejectRed }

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

/// Zero-shift native macOS split resize handle with balanced cursor push/pop and double-click reset.
struct PanelResizeHandle: View {
    let axis: Axis
    @Binding var value: Double
    let range: ClosedRange<Double>
    let defaultValue: Double
    /// +1 when dragging right/down grows the panel; -1 when dragging left/up grows it.
    let direction: Double
    var onCommit: (() -> Void)? = nil

    @State private var isHovering = false
    @State private var isDragging = false
    @State private var isCursorPushed = false
    @State private var dragStartValue: Double?
    @State private var hitLimit = false

    private var isActive: Bool { isHovering || isDragging }

    private func syncCursor(forceOff: Bool = false) {
        let shouldPush = !forceOff && (isHovering || isDragging)
        if shouldPush && !isCursorPushed {
            (axis == .horizontal ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push()
            isCursorPushed = true
        } else if !shouldPush && isCursorPushed {
            NSCursor.pop()
            isCursorPushed = false
        }
    }

    var body: some View {
        ZStack {
            Rectangle()
                .fill(PCTheme.borderSubtle)
                .frame(
                    width: axis == .horizontal ? 1 : nil,
                    height: axis == .vertical ? 1 : nil
                )
        }
        .overlay {
            ZStack {
                Color.clear
                if isActive {
                    Rectangle()
                        .fill(PCTheme.accentWarm.opacity(isDragging ? 0.9 : 0.55))
                        .frame(
                            width: axis == .horizontal ? 2 : nil,
                            height: axis == .vertical ? 2 : nil
                        )
                    Capsule()
                        .fill(PCTheme.accentWarm)
                        .frame(
                            width: axis == .horizontal ? 3 : 36,
                            height: axis == .vertical ? 3 : 28
                        )
                }
            }
            .frame(
                width: axis == .horizontal ? 9 : nil,
                height: axis == .vertical ? 9 : nil
            )
            .contentShape(Rectangle())
            .onHover { hovering in
                isHovering = hovering
                syncCursor()
            }
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { g in
                        let base = dragStartValue ?? value
                        dragStartValue = base
                        isDragging = true
                        let delta = (axis == .horizontal ? Double(g.translation.width) : Double(g.translation.height)) * direction
                        let raw = base + delta
                        let clamped = min(max(raw, range.lowerBound), range.upperBound)
                        value = clamped
                        let atBound = (raw <= range.lowerBound || raw >= range.upperBound)
                        if atBound && !hitLimit {
                            PCHaptics.alignment()
                            hitLimit = true
                        } else if !atBound {
                            hitLimit = false
                        }
                        syncCursor()
                    }
                    .onEnded { _ in
                        dragStartValue = nil
                        isDragging = false
                        hitLimit = false
                        syncCursor()
                        onCommit?()
                    }
            )
            .onTapGesture(count: 2) {
                PCHaptics.alignment()
                withAnimation(.easeOut(duration: 0.16)) {
                    value = min(max(defaultValue, range.lowerBound), range.upperBound)
                }
                onCommit?()
            }
        }
        .onDisappear {
            syncCursor(forceOff: true)
        }
        .help("Drag to resize · Double-click to reset")
    }
}

/// Semantic canvas cursors for panning, zooming, cropping, brushes, and split handles.
enum CanvasCursorKind: Equatable {
    case arrow
    case openHand
    case closedHand
    case zoomIn
    case zoomOut
    case crosshair
    case resizeLeftRight
}

/// Centralized canvas cursor controller coordinated with `PointingHandCursorManager`.
@MainActor
enum CanvasCursorManager {
    private(set) static var current: CanvasCursorKind = .arrow

    private static let zoomInCursor: NSCursor = makeLoupeCursor(isPlus: true)
    private static let zoomOutCursor: NSCursor = makeLoupeCursor(isPlus: false)

    private static func makeLoupeCursor(isPlus: Bool) -> NSCursor {
        let size = NSSize(width: 24, height: 24)
        let image = NSImage(size: size, flipped: false) { _ in
            let cx: CGFloat = 9.5
            let cy: CGFloat = 14.5
            let r: CGFloat = 6.5

            // Angled handle (bottom-right)
            let handle = NSBezierPath()
            handle.lineCapStyle = .round
            handle.move(to: NSPoint(x: cx + r * 0.72, y: cy - r * 0.72))
            handle.line(to: NSPoint(x: 20.5, y: 3.5))

            handle.lineWidth = 4.5
            NSColor.black.withAlphaComponent(0.78).setStroke()
            handle.stroke()

            handle.lineWidth = 2.2
            NSColor.white.setStroke()
            handle.stroke()

            // Lens circle
            let lensRect = NSRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
            let lens = NSBezierPath(ovalIn: lensRect)
            NSColor.black.withAlphaComponent(0.32).setFill()
            lens.fill()

            lens.lineWidth = 3.2
            NSColor.black.withAlphaComponent(0.78).setStroke()
            lens.stroke()

            lens.lineWidth = 1.5
            NSColor.white.setStroke()
            lens.stroke()

            // Plus / Minus glyph inside lens
            let glyph = NSBezierPath()
            glyph.lineCapStyle = .round
            glyph.move(to: NSPoint(x: cx - 3.0, y: cy))
            glyph.line(to: NSPoint(x: cx + 3.0, y: cy))
            if isPlus {
                glyph.move(to: NSPoint(x: cx, y: cy - 3.0))
                glyph.line(to: NSPoint(x: cx, y: cy + 3.0))
            }

            glyph.lineWidth = 2.8
            NSColor.black.withAlphaComponent(0.72).setStroke()
            glyph.stroke()

            glyph.lineWidth = 1.5
            NSColor.white.setStroke()
            glyph.stroke()

            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: 9, y: 9))
    }

    static func nsCursor(for kind: CanvasCursorKind) -> NSCursor {
        switch kind {
        case .arrow: return .arrow
        case .openHand: return .openHand
        case .closedHand: return .closedHand
        case .zoomIn: return zoomInCursor
        case .zoomOut: return zoomOutCursor
        case .crosshair: return .crosshair
        case .resizeLeftRight: return .resizeLeftRight
        }
    }

    static func set(_ kind: CanvasCursorKind, forceDuringDrag: Bool = false) {
        current = kind
        if forceDuringDrag || !PointingHandCursorManager.isActive {
            nsCursor(for: kind).set()
        }
    }

    static func clear() {
        current = .arrow
        if !PointingHandCursorManager.isActive {
            NSCursor.arrow.set()
        }
    }

    static func reapplyCurrent() {
        if !PointingHandCursorManager.isActive {
            nsCursor(for: current).set()
        }
    }
}

/// Ref-counted pointing-hand hover cursor manager (prevents stack imbalance & flicker across adjacent buttons).
@MainActor
enum PointingHandCursorManager {
    private static var activeCount = 0

    static var isActive: Bool { activeCount > 0 }

    static func enter() {
        activeCount += 1
        NSCursor.pointingHand.set()
    }

    static func exit() {
        activeCount = max(0, activeCount - 1)
        if activeCount == 0 {
            CanvasCursorManager.reapplyCurrent()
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
        Button {
            PCHaptics.tap()
            action()
        } label: {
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
        .accessibilityLabel(helpText.isEmpty ? icon : (helpText.components(separatedBy: " (").first ?? helpText))
        .accessibilityAddTraits(isActive ? .isSelected : [])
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
    @State private var lastTickBucket: Int?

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
                    .font(.system(size: 11, weight: isModified ? .semibold : .regular).monospacedDigit())
                    .foregroundColor(isDragging ? accentColor : (isModified ? PCTheme.textPrimary : PCTheme.textMuted))
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                PCHaptics.alignment()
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
                            let prev = value
                            if isBipolar && abs(v) < span * 0.014 {
                                v = 0
                            }
                            let notches: Double = fine ? 40.0 : 20.0
                            let bucket = Int(((v - range.lowerBound) / max(span, 1e-6) * notches).rounded())
                            if (isBipolar && v == 0 && prev != 0) ||
                                ((prev - defaultValue) * (v - defaultValue) < 0) {
                                PCHaptics.detent()
                            } else if (v <= range.lowerBound + 1e-6 && prev > range.lowerBound + 1e-6) ||
                                      (v >= range.upperBound - 1e-6 && prev < range.upperBound - 1e-6) {
                                PCHaptics.boundaryBump()
                            } else if let last = lastTickBucket, bucket != last {
                                PCHaptics.sliderTick()
                            }
                            lastTickBucket = bucket
                            value = v
                        }
                        .onEnded { _ in
                            isDragging = false
                            dragStartValue = nil
                            dragStartX = nil
                            lastTickBucket = nil
                            onCommit?()
                        }
                )
            }
            .frame(height: 16)
        }
        .padding(.vertical, 1.5)
        .onHover { isHovering = $0 }
        .help("Double-click to reset · Hold ⌥ for fine control")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(formattedValue)
        .accessibilityAdjustableAction { direction in
            let step = max((range.upperBound - range.lowerBound) / 40, precision == 0 ? 1 : 0)
            switch direction {
            case .increment: value = min(value + step, range.upperBound)
            case .decrement: value = max(value - step, range.lowerBound)
            @unknown default: return
            }
            onCommit?()
        }
        .accessibilityAction(named: "Reset") {
            value = defaultValue
            onCommit?()
        }
        .contextMenu {
            Button("Reset \(label)") {
                PCHaptics.alignment()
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
                            Button {
                                PCHaptics.alignment()
                                onReset()
                            } label: {
                                Image(systemName: "arrow.counterclockwise")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(isHoveringHeader ? PCTheme.accentWarm : PCTheme.textSecondary)
                                    .frame(width: 22, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .pointingHand()
                            .help("Reset \(title)")
                        }

                        if isModified || !isEnabled {
                            Button {
                                PCHaptics.alignment()
                                onToggleEnabled()
                            } label: {
                                Image(systemName: isEnabled ? "eye.fill" : "eye.slash")
                                    .font(.system(size: 11))
                                    .foregroundColor(isEnabled ? PCTheme.textSecondary : PCTheme.accentWarm)
                                    .frame(width: 22, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .pointingHand()
                            .help(isEnabled ? "Disable \(title)" : "Enable \(title)")
                        }
                    }

                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(isHoveringHeader ? PCTheme.textSecondary : PCTheme.textMuted)
                        .frame(width: 12)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(minHeight: 22)
                .padding(.leading, 9)
                .padding(.trailing, 10)
                .padding(.vertical, 8.5)
                .background(isHoveringHeader ? PCTheme.hoverBg : Color.clear)
                .contentShape(Rectangle())
                .pointingHand()
                .onHover { isHoveringHeader = $0 }
                .onTapGesture {
                    PCHaptics.tap()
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
            .font(.system(size: 10, weight: .bold).monospacedDigit())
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

// MARK: - Passive Scroll Haptics Bridge (macOS 14+)

enum ScrollHapticsAxis {
    case horizontal
    case vertical
    case both
}

private final class PassiveScrollHapticsView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

private struct ScrollHapticsBridge: NSViewRepresentable {
    let axis: ScrollHapticsAxis
    let step: CGFloat

    func makeCoordinator() -> Coordinator {
        Coordinator(axis: axis, step: step)
    }

    func makeNSView(context: Context) -> PassiveScrollHapticsView {
        let view = PassiveScrollHapticsView()
        context.coordinator.view = view
        context.coordinator.axis = axis
        context.coordinator.step = step
        context.coordinator.installMonitor()
        return view
    }

    func updateNSView(_ nsView: PassiveScrollHapticsView, context: Context) {
        context.coordinator.view = nsView
        context.coordinator.axis = axis
        context.coordinator.step = step
    }

    static func dismantleNSView(_ nsView: PassiveScrollHapticsView, coordinator: Coordinator) {
        coordinator.removeMonitor()
    }

    final class Coordinator {
        weak var view: PassiveScrollHapticsView?
        var axis: ScrollHapticsAxis
        var step: CGFloat
        private var accum: CGFloat = 0
        private var monitor: Any?

        init(axis: ScrollHapticsAxis, step: CGFloat) {
            self.axis = axis
            self.step = max(12, step)
        }

        func installMonitor() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                let eventWinID = event.window.map(ObjectIdentifier.init)
                let loc = event.locationInWindow
                let dx = event.scrollingDeltaX
                let dy = event.scrollingDeltaY
                let precise = event.hasPreciseScrollingDeltas
                let phase = event.phase
                let momentum = event.momentumPhase

                MainActor.assumeIsolated {
                    guard let self,
                          PCHaptics.isEnabled,
                          let view = self.view,
                          !view.isHiddenOrHasHiddenAncestor,
                          let win = view.window,
                          let eventWinID,
                          ObjectIdentifier(win) == eventWinID,
                          win.isKeyWindow,
                          win.attachedSheet == nil else {
                        return
                    }
                    let pt = view.convert(loc, from: nil)
                    guard view.bounds.contains(pt) else { return }

                    // Ignore momentum coasting so ticks only feel physical while fingers scroll.
                    guard momentum.isEmpty else { return }
                    if phase == .began || phase == .ended || phase == .cancelled {
                        self.accum = 0
                        if phase != .began { return }
                    }

                    let adx = abs(dx)
                    let ady = abs(dy)
                    let delta: CGFloat
                    switch self.axis {
                    case .horizontal:
                        guard adx >= ady * 0.7 else { return }
                        delta = adx
                    case .vertical:
                        guard ady >= adx * 0.7 else { return }
                        delta = ady
                    case .both:
                        delta = max(adx, ady)
                    }

                    guard delta > 0 else { return }
                    if precise {
                        self.accum += delta
                        if self.accum >= self.step {
                            self.accum = self.accum.truncatingRemainder(dividingBy: self.step)
                            PCHaptics.scrollTick()
                        }
                    } else {
                        PCHaptics.scrollTick(minInterval: 0.065)
                    }
                }
                return event
            }
        }

        func removeMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        deinit {
            removeMonitor()
        }
    }
}

extension View {
    /// Emits rate-limited native macOS Force Touch ticks during active trackpad/wheel scrolling.
    func pcScrollHaptics(axis: ScrollHapticsAxis, step: CGFloat = 96) -> some View {
        background(ScrollHapticsBridge(axis: axis, step: step).allowsHitTesting(false))
    }
}
