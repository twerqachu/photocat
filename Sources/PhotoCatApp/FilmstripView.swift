import AppKit
import QuartzCore
import SwiftUI

// MARK: - Decoupled Filmstrip Model & Store

struct FilmstripSlide: Equatable, Identifiable, Sendable {
    let id: Int64
    let thumbPath: String
    let editedThumbPath: String?
    let filename: String
    let flag: Int
    let isEdited: Bool
    let isFavorite: Bool
    let aspectRatio: CGFloat

    init(photo: PhotoItem) {
        self.id = photo.id
        self.thumbPath = photo.thumbPath
        self.editedThumbPath = photo.editedThumbPath
        self.filename = photo.filename
        self.flag = photo.flag
        self.isEdited = photo.isEdited
        self.isFavorite = photo.isFavorite
        let rawAspect: CGFloat
        if photo.width > 0 && photo.height > 0 {
            rawAspect = CGFloat(photo.width) / CGFloat(photo.height)
        } else {
            rawAspect = 1.5
        }
        self.aspectRatio = min(max(rawAspect, 0.65), 1.65)
    }
}

/// Dedicated filmstrip state channel decoupled from monolithic AppState @Published invalidations.
/// Intentionally NOT ObservableObject so scrolling, hover, and selection updates bypass SwiftUI body diffing.
@MainActor
final class FilmstripStore {
    struct Change: OptionSet, Sendable {
        let rawValue: Int
        static let slides = Change(rawValue: 1 << 0)
        static let selection = Change(rawValue: 1 << 1)
        static let active = Change(rawValue: 1 << 2)
        static let thumbnails = Change(rawValue: 1 << 3)
        static let emptyMessage = Change(rawValue: 1 << 4)
    }

    private(set) var slides: [FilmstripSlide] = []
    private(set) var indexByID: [Int64: Int] = [:]
    private(set) var activePhotoID: Int64?
    private(set) var selectedPhotoIDs: Set<Int64> = []
    private(set) var thumbnailRevision: Int = 0
    private(set) var emptyMessage: String = "No photos"
    var isUserScrolling: Bool = false

    var onChange: ((Change) -> Void)?
    var onSelectPhoto: ((Int64, NSEvent.ModifierFlags) -> Void)?
    var onNavigateDelta: ((Int) -> Void)?

    func updateSlides(from photos: [PhotoItem], filter: FilmstripFilter) {
        let newMessage = "No photos match '\(filter.rawValue)'"
        let newSlides = photos.map(FilmstripSlide.init(photo:))
        var changes: Change = []

        if newSlides != slides {
            slides = newSlides
            var map = [Int64: Int]()
            map.reserveCapacity(newSlides.count)
            for (idx, slide) in newSlides.enumerated() {
                map[slide.id] = idx
            }
            indexByID = map
            changes.insert(.slides)
        }

        if newMessage != emptyMessage {
            emptyMessage = newMessage
            changes.insert(.emptyMessage)
        }

        if !changes.isEmpty {
            onChange?(changes)
        }
    }

    func setActivePhotoID(_ id: Int64?) {
        guard id != activePhotoID else { return }
        activePhotoID = id
        onChange?(.active)
    }

    func setSelectedPhotoIDs(_ ids: Set<Int64>) {
        guard ids != selectedPhotoIDs else { return }
        selectedPhotoIDs = ids
        onChange?(.selection)
    }

    func setThumbnailRevision(_ rev: Int) {
        guard rev != thumbnailRevision else { return }
        thumbnailRevision = rev
        ThumbnailCache.shared.invalidateMissingEditedPaths()
        onChange?(.thumbnails)
    }
}

// MARK: - SwiftUI Shell

struct FilmstripView: View, Equatable {
    let store: FilmstripStore
    let height: CGFloat
    let palette: PCThemePalette

    static func == (lhs: FilmstripView, rhs: FilmstripView) -> Bool {
        lhs.store === rhs.store
            && abs(lhs.height - rhs.height) < 0.25
            && lhs.palette == rhs.palette
    }

    var body: some View {
        HStack(spacing: 0) {
            Button {
                PCHaptics.alignment()
                store.onNavigateDelta?(-1)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(PCTheme.textMuted)
                    .frame(width: 24)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHand()
            .help("Previous Photo (←)")

            FilmstripStripRepresentable(
                store: store,
                height: height,
                palette: palette
            )

            Button {
                PCHaptics.alignment()
                store.onNavigateDelta?(1)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(PCTheme.textMuted)
                    .frame(width: 24)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHand()
            .help("Next Photo (→)")
        }
        .padding(.horizontal, 4)
        .frame(height: height)
        .background(palette.panelBg)
    }
}

/// Floating glass filter pill positioned left of CanvasTriageHUD above the full-width filmstrip.
struct FilmstripFilterHUD: View {
    @Binding var selection: FilmstripFilter

    var body: some View {
        HStack(spacing: 2) {
            ForEach(FilmstripFilter.allCases) { f in
                let active = selection == f
                Button {
                    PCHaptics.tap()
                    withAnimation(.easeInOut(duration: 0.12)) {
                        selection = f
                    }
                } label: {
                    Text(f.rawValue)
                        .font(.system(size: 10, weight: active ? .bold : .semibold))
                        .foregroundColor(active ? PCTheme.accentForeground : PCTheme.textSecondary)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(Capsule().fill(active ? PCTheme.accentWarm : Color.clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .pointingHand()
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 4)
        .background(Capsule().fill(.ultraThinMaterial))
        .background(Capsule().fill(PCTheme.glassTint))
        .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 10, y: 3)
    }
}

// MARK: - AppKit Bridge

private struct FilmstripStripRepresentable: NSViewRepresentable {
    let store: FilmstripStore
    let height: CGFloat
    let palette: PCThemePalette

    func makeNSView(context: Context) -> FilmstripContainerView {
        FilmstripContainerView(store: store, height: height, palette: palette)
    }

    func updateNSView(_ nsView: FilmstripContainerView, context: Context) {
        nsView.update(store: store, height: height, palette: palette)
    }

    static func dismantleNSView(_ nsView: FilmstripContainerView, coordinator: ()) {
        nsView.teardown()
    }
}

// MARK: - Cached Rasterized Badge Assets

@MainActor
private enum FilmstripBadgeAssets {
    private static var cache: [String: CGImage] = [:]

    static func symbol(_ name: String, pointSize: CGFloat, color: NSColor, keyTag: String) -> CGImage? {
        let key = "\(name)|\(Int((pointSize * 10).rounded()))|\(keyTag)"
        if let hit = cache[key] { return hit }
        let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg) else {
            return nil
        }
        let scale: CGFloat = 2.0
        let pxW = max(1, Int(ceil(base.size.width * scale)))
        let pxH = max(1, Int(ceil(base.size.height * scale)))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.scaleBy(x: scale, y: scale)
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        base.draw(in: CGRect(origin: .zero, size: base.size))
        NSGraphicsContext.restoreGraphicsState()
        guard let cg = ctx.makeImage() else { return nil }
        cache[key] = cg
        return cg
    }
}

private func nsColor(from rgb: (Double, Double, Double), alpha: CGFloat = 1.0) -> NSColor {
    NSColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: alpha)
}

private func rgbTag(_ rgb: (Double, Double, Double)) -> String {
    "\(Int((rgb.0 * 255).rounded()))_\(Int((rgb.1 * 255).rounded()))_\(Int((rgb.2 * 255).rounded()))"
}

// MARK: - Pure CALayer Filmstrip Cell

private final class FilmstripCellView: NSView {
    override var isFlipped: Bool { true }

    var boundIndex: Int = -1
    var boundPhotoID: Int64 = -1
    var decodeToken: ThumbnailCache.DecodeToken?

    private let clipLayer = CALayer()
    private let imageLayer = CALayer()
    private let placeholderLayer = CALayer()
    private let borderLayer = CAShapeLayer()
    private let flagLayer = CALayer()
    private let editedDotLayer = CALayer()
    private let heartLayer = CALayer()

    private var currentCornerRadius: CGFloat = 6

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false

        clipLayer.masksToBounds = true
        layer?.addSublayer(clipLayer)

        imageLayer.contentsGravity = .resizeAspect
        imageLayer.magnificationFilter = .trilinear
        imageLayer.minificationFilter = .trilinear
        imageLayer.contentsScale = 2.0
        clipLayer.addSublayer(imageLayer)

        placeholderLayer.contentsGravity = .resizeAspect
        placeholderLayer.contentsScale = 2.0
        placeholderLayer.contents = FilmstripBadgeAssets.symbol(
            "photo",
            pointSize: 14,
            color: NSColor(white: 1.0, alpha: 0.35),
            keyTag: "muted"
        )
        clipLayer.addSublayer(placeholderLayer)

        borderLayer.fillColor = nil
        layer?.addSublayer(borderLayer)

        flagLayer.contentsGravity = .resizeAspect
        flagLayer.contentsScale = 2.0
        flagLayer.isHidden = true
        layer?.addSublayer(flagLayer)

        editedDotLayer.cornerRadius = 3.0
        editedDotLayer.borderColor = NSColor(white: 0.0, alpha: 0.5).cgColor
        editedDotLayer.borderWidth = 0.5
        editedDotLayer.isHidden = true
        layer?.addSublayer(editedDotLayer)

        heartLayer.contentsGravity = .resizeAspect
        heartLayer.contentsScale = 2.0
        heartLayer.shadowColor = NSColor.black.cgColor
        heartLayer.shadowOpacity = 0.7
        heartLayer.shadowRadius = 1.5
        heartLayer.shadowOffset = .zero
        heartLayer.isHidden = true
        layer?.addSublayer(heartLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        decodeToken?.cancel()
        decodeToken = nil
        boundIndex = -1
        boundPhotoID = -1
    }

    func applyGeometry(cornerRadius: CGFloat, backingScale: CGFloat) {
        currentCornerRadius = cornerRadius
        let b = bounds
        let scale = max(1.0, backingScale)

        clipLayer.frame = b
        clipLayer.cornerRadius = cornerRadius
        imageLayer.frame = clipLayer.bounds
        imageLayer.contentsScale = scale

        let phSize: CGFloat = 18
        placeholderLayer.frame = CGRect(
            x: (b.width - phSize) * 0.5,
            y: (b.height - phSize) * 0.5,
            width: phSize,
            height: phSize
        )
        placeholderLayer.contentsScale = scale

        flagLayer.frame = CGRect(x: b.width - 15, y: 4, width: 11, height: 11)
        flagLayer.contentsScale = scale

        heartLayer.frame = CGRect(x: b.width - 15, y: b.height - 15, width: 11, height: 11)
        heartLayer.contentsScale = scale

        let dotX: CGFloat = heartLayer.isHidden ? (b.width - 10) : (b.width - 24)
        editedDotLayer.frame = CGRect(x: dotX, y: b.height - 10, width: 6, height: 6)

        borderLayer.frame = b
        updateBorderPath(lineWidth: borderLayer.lineWidth)
        if let l = layer {
            l.shadowPath = CGPath(roundedRect: b, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        }
    }

    private func updateBorderPath(lineWidth: CGFloat) {
        let inset = lineWidth * 0.5
        let rect = bounds.insetBy(dx: inset, dy: inset)
        let r = max(0, currentCornerRadius - inset)
        borderLayer.path = CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
    }

    func updateVisualState(
        slide: FilmstripSlide,
        isActive: Bool,
        isSelected: Bool,
        isHovering: Bool,
        palette: PCThemePalette
    ) {
        let lw: CGFloat = (isActive || isSelected) ? 2.0 : 1.0
        borderLayer.lineWidth = lw
        if isActive {
            borderLayer.strokeColor = nsColor(from: palette.accentWarmRGB).cgColor
        } else if isSelected {
            borderLayer.strokeColor = nsColor(from: palette.accentBlueRGB).cgColor
        } else if isHovering {
            borderLayer.strokeColor = NSColor(white: 1.0, alpha: 0.32).cgColor
        } else {
            borderLayer.strokeColor = NSColor(white: 1.0, alpha: 0.08).cgColor
        }
        updateBorderPath(lineWidth: lw)

        if let l = layer {
            if isActive {
                l.shadowColor = nsColor(from: palette.accentWarmRGB).cgColor
                l.shadowOpacity = 0.35
                l.shadowRadius = 5.0
                l.shadowOffset = .zero
                l.shadowPath = CGPath(
                    roundedRect: bounds,
                    cornerWidth: currentCornerRadius,
                    cornerHeight: currentCornerRadius,
                    transform: nil
                )
            } else {
                l.shadowOpacity = 0.0
            }
            l.opacity = slide.flag == -1 ? 0.42 : (isActive ? 1.0 : (isHovering ? 0.94 : 0.76))
        }

        if slide.flag == 1 {
            flagLayer.isHidden = false
            flagLayer.contents = FilmstripBadgeAssets.symbol(
                "flag.fill",
                pointSize: 10,
                color: nsColor(from: palette.pickGreenRGB),
                keyTag: "pick_\(rgbTag(palette.pickGreenRGB))"
            )
        } else if slide.flag == -1 {
            flagLayer.isHidden = false
            flagLayer.contents = FilmstripBadgeAssets.symbol(
                "xmark.circle.fill",
                pointSize: 10,
                color: nsColor(from: palette.rejectRedRGB),
                keyTag: "rej_\(rgbTag(palette.rejectRedRGB))"
            )
        } else {
            flagLayer.isHidden = true
        }

        if slide.isFavorite {
            heartLayer.isHidden = false
            heartLayer.contents = FilmstripBadgeAssets.symbol(
                "heart.fill",
                pointSize: 10,
                color: .systemPink,
                keyTag: "pink"
            )
        } else {
            heartLayer.isHidden = true
        }

        if slide.isEdited {
            editedDotLayer.isHidden = false
            editedDotLayer.backgroundColor = nsColor(from: palette.accentBlueRGB).cgColor
            let dotX: CGFloat = heartLayer.isHidden ? (bounds.width - 10) : (bounds.width - 24)
            editedDotLayer.frame = CGRect(x: dotX, y: bounds.height - 10, width: 6, height: 6)
        } else {
            editedDotLayer.isHidden = true
        }
    }

    func configure(
        index: Int,
        slide: FilmstripSlide,
        isActive: Bool,
        isSelected: Bool,
        isHovering: Bool,
        palette: PCThemePalette,
        cornerRadius: CGFloat,
        backingScale: CGFloat,
        reloadThumb: Bool
    ) {
        let samePhoto = (boundPhotoID == slide.id)
        boundIndex = index
        boundPhotoID = slide.id

        clipLayer.backgroundColor = nsColor(from: palette.stageRGB).cgColor
        applyGeometry(cornerRadius: cornerRadius, backingScale: backingScale)
        updateVisualState(
            slide: slide,
            isActive: isActive,
            isSelected: isSelected,
            isHovering: isHovering,
            palette: palette
        )

        guard !samePhoto || reloadThumb else { return }

        decodeToken?.cancel()
        decodeToken = nil

        if let hit = ThumbnailCache.shared.cachedFilmstripCGImage(
            editedPath: slide.editedThumbPath,
            thumbPath: slide.thumbPath
        ) {
            imageLayer.contents = hit
            placeholderLayer.isHidden = true
            return
        }

        if !samePhoto {
            imageLayer.contents = nil
            placeholderLayer.isHidden = false
        }

        let targetPhotoID = slide.id
        let maxPx = max(ThumbnailCache.filmstripMaxPixelSize, Int(ceil(bounds.height * max(1.0, backingScale) * 1.65)))
        decodeToken = ThumbnailCache.shared.loadFilmstripCGImage(
            editedPath: slide.editedThumbPath,
            thumbPath: slide.thumbPath,
            maxPixelSize: maxPx,
            isPrefetch: false
        ) { [weak self] cg in
            MainActor.assumeIsolated {
                guard let self, self.boundPhotoID == targetPhotoID else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                if let cg {
                    self.imageLayer.contents = cg
                    self.placeholderLayer.isHidden = true
                } else if self.imageLayer.contents == nil {
                    self.placeholderLayer.isHidden = false
                }
                CATransaction.commit()
            }
        }
    }
}

// MARK: - Native Horizontal Scroll View

private final class FilmstripScrollView: NSScrollView {
    private var preciseHapticAccum: CGFloat = 0
    private let hapticStep: CGFloat = 64

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        hasHorizontalScroller = false
        hasVerticalScroller = false
        drawsBackground = false
        horizontalScrollElasticity = .automatic
        verticalScrollElasticity = .none
        usesPredominantAxisScrolling = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func scrollWheel(with event: NSEvent) {
        // Vertical mouse wheel → smooth horizontal filmstrip scroll
        if !event.hasPreciseScrollingDeltas && abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) {
            let docW = documentView?.bounds.width ?? 0
            let clipW = contentView.bounds.width
            let maxX = max(0, docW - clipW)
            let delta = event.scrollingDeltaY * 18.0
            let nextX = min(max(contentView.bounds.origin.x - delta, 0), maxX)
            if abs(nextX - contentView.bounds.origin.x) > 0.1 {
                contentView.scroll(to: NSPoint(x: nextX, y: 0))
                reflectScrolledClipView(contentView)
                if PCHaptics.isEnabled {
                    PCHaptics.scrollTick(minInterval: 0.065)
                }
            }
            return
        }

        // Trackpad horizontal scrolling runs 100% natively in AppKit / CoreAnimation.
        super.scrollWheel(with: event)

        guard PCHaptics.isEnabled, event.momentumPhase.isEmpty else { return }
        if event.phase == .began || event.phase == .ended || event.phase == .cancelled {
            preciseHapticAccum = 0
            if event.phase != .began { return }
        }
        let adx = abs(event.scrollingDeltaX)
        let ady = abs(event.scrollingDeltaY)
        guard adx >= ady * 0.7, adx > 0 else { return }
        if event.hasPreciseScrollingDeltas {
            preciseHapticAccum += adx
            if preciseHapticAccum >= hapticStep {
                preciseHapticAccum = preciseHapticAccum.truncatingRemainder(dividingBy: hapticStep)
                PCHaptics.scrollTick()
            }
        } else {
            PCHaptics.scrollTick(minInterval: 0.065)
        }
    }
}

// MARK: - Flipped Document View (Click / Hover / Cursor)

private final class FilmstripDocumentView: NSView {
    override var isFlipped: Bool { true }

    var onClickAtPoint: ((CGPoint, NSEvent.ModifierFlags) -> Void)?
    var onHoverAtPoint: ((CGPoint?) -> Void)?
    var isUserScrolling: (() -> Bool)?

    private var trackingArea: NSTrackingArea?
    private var mouseDownPoint: CGPoint?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        if isUserScrolling?() == true { return }
        let pt = convert(event.locationInWindow, from: nil)
        onHoverAtPoint?(pt)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverAtPoint?(nil)
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseUp(with event: NSEvent) {
        let upPt = convert(event.locationInWindow, from: nil)
        defer { mouseDownPoint = nil }
        guard let downPt = mouseDownPoint else { return }
        let dist = hypot(upPt.x - downPt.x, upPt.y - downPt.y)
        guard dist < 5.0 else { return }
        onClickAtPoint?(upPt, event.modifierFlags)
    }

    override func resetCursorRects() {
        addCursorRect(visibleRect, cursor: .pointingHand)
    }
}

// MARK: - Virtualized Filmstrip Container

@MainActor
private final class FilmstripContainerView: NSView {
    private static let horizontalPadding: CGFloat = 6
    private static let itemSpacing: CGFloat = 8
    private static let overscanCount: Int = 3

    private weak var store: FilmstripStore?
    private var palette: PCThemePalette
    private var currentHeight: CGFloat

    private let scrollView = FilmstripScrollView()
    private let documentView = FilmstripDocumentView()
    private let emptyLabel = NSTextField(labelWithString: "")

    private var slideFrames: [CGRect] = []
    private var documentWidth: CGFloat = 0
    private var activeCells: [Int: FilmstripCellView] = [:]
    private var reusePool: [FilmstripCellView] = []
    private var prefetchTokens: [Int: ThumbnailCache.DecodeToken] = [:]

    private var hoveredIndex: Int?
    private var lastActivePhotoID: Int64?
    private var lastSelectedPhotoIDs: Set<Int64> = []
    private var lastVisibleMinX: CGFloat = 0
    private var lastActiveChangeTime: CFTimeInterval = 0
    private var didPerformInitialCenter = false

    private var boundsObserver: NSObjectProtocol?
    private var liveScrollStartObserver: NSObjectProtocol?
    private var liveScrollEndObserver: NSObjectProtocol?

    init(store: FilmstripStore, height: CGFloat, palette: PCThemePalette) {
        self.store = store
        self.currentHeight = height
        self.palette = palette
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: height))
        setupViews()
        bindStore(store)
        installObservers()
        rebuildLayout(rebindAll: true, centerActive: true, animateCenter: false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let boundsObserver { NotificationCenter.default.removeObserver(boundsObserver) }
        if let liveScrollStartObserver { NotificationCenter.default.removeObserver(liveScrollStartObserver) }
        if let liveScrollEndObserver { NotificationCenter.default.removeObserver(liveScrollEndObserver) }
    }

    private func setupViews() {
        wantsLayer = true
        scrollView.documentView = documentView
        scrollView.contentView.postsBoundsChangedNotifications = true
        addSubview(scrollView)

        documentView.isUserScrolling = { [weak self] in
            self?.store?.isUserScrolling ?? false
        }
        documentView.onClickAtPoint = { [weak self] pt, mods in
            self?.handleClick(at: pt, modifiers: mods)
        }
        documentView.onHoverAtPoint = { [weak self] pt in
            self?.handleHover(at: pt)
        }

        emptyLabel.font = .systemFont(ofSize: 11)
        emptyLabel.textColor = NSColor(white: 1.0, alpha: 0.48)
        emptyLabel.isHidden = true
        emptyLabel.alignment = .left
        addSubview(emptyLabel)
    }

    private func bindStore(_ store: FilmstripStore) {
        self.store = store
        lastActivePhotoID = store.activePhotoID
        lastSelectedPhotoIDs = store.selectedPhotoIDs
        emptyLabel.stringValue = store.emptyMessage
        store.onChange = { [weak self] changes in
            self?.handleStoreChange(changes)
        }
    }

    private func installObservers() {
        let nc = NotificationCenter.default
        boundsObserver = nc.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scrollView.contentView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleScrollBoundsChanged()
            }
        }
        liveScrollStartObserver = nc.addObserver(
            forName: NSScrollView.willStartLiveScrollNotification,
            object: scrollView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.store?.isUserScrolling = true
                self.clearHover()
            }
        }
        liveScrollEndObserver = nc.addObserver(
            forName: NSScrollView.didEndLiveScrollNotification,
            object: scrollView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.store?.isUserScrolling = false
                self.updatePrefetchWindow(direction: self.scrollView.contentView.bounds.minX >= self.lastVisibleMinX ? 1 : -1)
                self.reevaluateHoverFromCurrentMouse()
            }
        }
    }

    func update(store: FilmstripStore, height: CGFloat, palette: PCThemePalette) {
        let storeChanged = self.store !== store
        let heightChanged = abs(currentHeight - height) >= 0.25
        let paletteChanged = self.palette != palette

        self.palette = palette
        if storeChanged {
            self.store?.onChange = nil
            bindStore(store)
        }
        if heightChanged {
            currentHeight = height
        }

        if storeChanged || heightChanged {
            rebuildLayout(rebindAll: true, centerActive: storeChanged, animateCenter: false)
        } else if paletteChanged {
            refreshVisibleCellVisuals()
        }
    }

    func teardown() {
        store?.onChange = nil
        store?.isUserScrolling = false
        if let boundsObserver {
            NotificationCenter.default.removeObserver(boundsObserver)
            self.boundsObserver = nil
        }
        if let liveScrollStartObserver {
            NotificationCenter.default.removeObserver(liveScrollStartObserver)
            self.liveScrollStartObserver = nil
        }
        if let liveScrollEndObserver {
            NotificationCenter.default.removeObserver(liveScrollEndObserver)
            self.liveScrollEndObserver = nil
        }
        cancelAllPrefetches()
        for cell in activeCells.values {
            cell.prepareForReuse()
        }
        activeCells.removeAll()
        reusePool.removeAll()
    }

    override func layout() {
        super.layout()
        scrollView.frame = bounds
        let labelH: CGFloat = 18
        emptyLabel.frame = CGRect(
            x: 16,
            y: (bounds.height - labelH) * 0.5,
            width: max(0, bounds.width - 32),
            height: labelH
        )
        documentView.frame.size.height = max(currentHeight, bounds.height)
        clampScrollOrigin()
        if !didPerformInitialCenter, bounds.width > 0, store?.activePhotoID != nil {
            didPerformInitialCenter = true
            scrollToActiveSlide(animated: false)
        }
        syncVisibleCells(reloadThumb: false)
    }

    private func handleStoreChange(_ changes: FilmstripStore.Change) {
        guard let store else { return }

        if changes.contains(.emptyMessage) {
            emptyLabel.stringValue = store.emptyMessage
        }

        if changes.contains(.slides) {
            lastActivePhotoID = store.activePhotoID
            lastSelectedPhotoIDs = store.selectedPhotoIDs
            let shouldCenter = !didPerformInitialCenter && store.activePhotoID != nil
            rebuildLayout(rebindAll: true, centerActive: shouldCenter, animateCenter: false)
            if shouldCenter && bounds.width > 0 {
                didPerformInitialCenter = true
            }
            return
        }

        var dirtyIndices = Set<Int>()
        if changes.contains(.selection) {
            let oldSel = lastSelectedPhotoIDs
            let newSel = store.selectedPhotoIDs
            let diff = oldSel.symmetricDifference(newSel)
            lastSelectedPhotoIDs = newSel
            for id in diff {
                if let idx = store.indexByID[id] { dirtyIndices.insert(idx) }
            }
        }

        var activeChanged = false
        if changes.contains(.active) {
            activeChanged = true
            if let oldID = lastActivePhotoID, let oldIdx = store.indexByID[oldID] {
                dirtyIndices.insert(oldIdx)
            }
            lastActivePhotoID = store.activePhotoID
            if let newID = lastActivePhotoID, let newIdx = store.indexByID[newID] {
                dirtyIndices.insert(newIdx)
            }
        }

        if !dirtyIndices.isEmpty {
            let slides = store.slides
            let activeID = store.activePhotoID
            let selectedIDs = store.selectedPhotoIDs
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for idx in dirtyIndices {
                guard let cell = activeCells[idx], idx >= 0, idx < slides.count else { continue }
                let slide = slides[idx]
                cell.updateVisualState(
                    slide: slide,
                    isActive: activeID == slide.id,
                    isSelected: selectedIDs.contains(slide.id),
                    isHovering: hoveredIndex == idx,
                    palette: palette
                )
            }
            CATransaction.commit()
        }

        if changes.contains(.thumbnails) {
            syncVisibleCells(reloadThumb: true)
            cancelAllPrefetches()
            updatePrefetchWindow(direction: 1)
        }

        if activeChanged {
            let now = CACurrentMediaTime()
            let rapid = (now - lastActiveChangeTime) < 0.14
            lastActiveChangeTime = now
            scrollToActiveSlide(animated: !rapid)
        }
    }

    private func rebuildLayout(rebindAll: Bool, centerActive: Bool, animateCenter: Bool) {
        guard let store else { return }
        let slides = store.slides
        let slideHeight = max(44, currentHeight - 20)
        let yOffset = floor((currentHeight - slideHeight) * 0.5)

        var frames: [CGRect] = []
        frames.reserveCapacity(slides.count)
        var x: CGFloat = Self.horizontalPadding
        for slide in slides {
            let w = floor(slideHeight * slide.aspectRatio)
            frames.append(CGRect(x: x, y: yOffset, width: w, height: slideHeight))
            x += w + Self.itemSpacing
        }
        if !slides.isEmpty {
            x = x - Self.itemSpacing + Self.horizontalPadding
        }
        slideFrames = frames
        documentWidth = x

        emptyLabel.isHidden = !slides.isEmpty
        emptyLabel.stringValue = store.emptyMessage
        scrollView.isHidden = slides.isEmpty

        let docH = max(currentHeight, bounds.height)
        documentView.frame = CGRect(x: 0, y: 0, width: max(bounds.width, documentWidth), height: docH)
        clampScrollOrigin()

        if rebindAll {
            recycleAllCells()
            cancelAllPrefetches()
        }

        if centerActive {
            scrollToActiveSlide(animated: animateCenter)
        }

        syncVisibleCells(reloadThumb: false)
        updatePrefetchWindow(direction: 1)
        documentView.window?.invalidateCursorRects(for: documentView)
    }

    private func clampScrollOrigin() {
        let clipW = scrollView.contentView.bounds.width
        let maxX = max(0, documentWidth - clipW)
        let curX = scrollView.contentView.bounds.origin.x
        let clamped = min(max(curX, 0), maxX)
        if abs(clamped - curX) > 0.1 {
            scrollView.contentView.setBoundsOrigin(NSPoint(x: clamped, y: 0))
        }
    }

    private func scrollToActiveSlide(animated: Bool) {
        guard let store,
              !store.isUserScrolling,
              let activeID = store.activePhotoID,
              let idx = store.indexByID[activeID],
              idx >= 0, idx < slideFrames.count else {
            return
        }
        let clipW = scrollView.contentView.bounds.width
        guard clipW > 0 else { return }
        let frame = slideFrames[idx]
        let maxX = max(0, documentWidth - clipW)
        let targetX = min(max(frame.midX - clipW * 0.5, 0), maxX)
        let curX = scrollView.contentView.bounds.origin.x
        guard abs(targetX - curX) > 1.0 else { return }

        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.15
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                scrollView.contentView.animator().setBoundsOrigin(NSPoint(x: targetX, y: 0))
            }
            scrollView.reflectScrolledClipView(scrollView.contentView)
        } else {
            scrollView.contentView.setBoundsOrigin(NSPoint(x: targetX, y: 0))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            syncVisibleCells(reloadThumb: false)
        }
    }

    private func handleScrollBoundsChanged() {
        let newMinX = scrollView.contentView.bounds.minX
        let direction = newMinX >= lastVisibleMinX ? 1 : -1
        lastVisibleMinX = newMinX
        syncVisibleCells(reloadThumb: false)
        updatePrefetchWindow(direction: direction)
    }

    private func visibleSlideRange(for visibleRect: CGRect) -> Range<Int> {
        let count = slideFrames.count
        guard count > 0, visibleRect.width > 0 else { return 0..<0 }

        let minX = visibleRect.minX
        let maxX = visibleRect.maxX

        // Binary search for first slide whose maxX >= minX
        var lo = 0
        var hi = count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if slideFrames[mid].maxX < minX {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        let firstVisible = lo

        // Binary search for first slide whose minX > maxX
        lo = firstVisible
        hi = count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if slideFrames[mid].minX <= maxX {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        let lastVisibleExclusive = lo

        let start = max(0, firstVisible - Self.overscanCount)
        let end = min(count, lastVisibleExclusive + Self.overscanCount)
        return start..<end
    }

    private func syncVisibleCells(reloadThumb: Bool) {
        guard let store else { return }
        let slides = store.slides
        guard !slides.isEmpty else {
            recycleAllCells()
            return
        }

        let range = visibleSlideRange(for: scrollView.documentVisibleRect)
        let slideHeight = max(44, currentHeight - 20)
        let cornerR = min(8, max(5, slideHeight * 0.08))
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        // Recycle cells outside visible range
        var toRecycle: [Int] = []
        for idx in activeCells.keys where !range.contains(idx) {
            toRecycle.append(idx)
        }
        for idx in toRecycle {
            if let cell = activeCells.removeValue(forKey: idx) {
                cell.prepareForReuse()
                cell.isHidden = true
                reusePool.append(cell)
            }
        }

        let activeID = store.activePhotoID
        let selectedIDs = store.selectedPhotoIDs

        // Bind visible cells
        for idx in range {
            let slide = slides[idx]
            let frame = slideFrames[idx]
            let cell: FilmstripCellView
            if let existing = activeCells[idx] {
                cell = existing
            } else if let pooled = reusePool.popLast() {
                cell = pooled
                cell.isHidden = false
                activeCells[idx] = cell
            } else {
                cell = FilmstripCellView(frame: frame)
                documentView.addSubview(cell)
                activeCells[idx] = cell
            }

            if cell.frame != frame {
                cell.frame = frame
            }
            if !slide.filename.isEmpty && cell.toolTip != slide.filename {
                cell.toolTip = slide.filename
            }

            cell.configure(
                index: idx,
                slide: slide,
                isActive: activeID == slide.id,
                isSelected: selectedIDs.contains(slide.id),
                isHovering: hoveredIndex == idx,
                palette: palette,
                cornerRadius: cornerR,
                backingScale: scale,
                reloadThumb: reloadThumb
            )
        }

        CATransaction.commit()
    }

    private func refreshVisibleCellVisuals() {
        guard let store else { return }
        let slides = store.slides
        let activeID = store.activePhotoID
        let selectedIDs = store.selectedPhotoIDs
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (idx, cell) in activeCells {
            guard idx >= 0, idx < slides.count else { continue }
            let slide = slides[idx]
            cell.updateVisualState(
                slide: slide,
                isActive: activeID == slide.id,
                isSelected: selectedIDs.contains(slide.id),
                isHovering: hoveredIndex == idx,
                palette: palette
            )
        }
        CATransaction.commit()
    }

    private func recycleAllCells() {
        for cell in activeCells.values {
            cell.prepareForReuse()
            cell.isHidden = true
            reusePool.append(cell)
        }
        activeCells.removeAll()
    }

    private func updatePrefetchWindow(direction: Int) {
        guard let store else { return }
        let slides = store.slides
        guard !slides.isEmpty else {
            cancelAllPrefetches()
            return
        }

        let visRange = visibleSlideRange(for: scrollView.documentVisibleRect)
        let pfStart: Int
        let pfEnd: Int
        if direction >= 0 {
            pfStart = max(0, visRange.lowerBound - 4)
            pfEnd = min(slides.count, visRange.upperBound + 12)
        } else {
            pfStart = max(0, visRange.lowerBound - 12)
            pfEnd = min(slides.count, visRange.upperBound + 4)
        }
        let pfRange = pfStart..<pfEnd

        // Cancel stale prefetch requests outside directional window
        var stale: [Int] = []
        for idx in prefetchTokens.keys where !pfRange.contains(idx) {
            stale.append(idx)
        }
        for idx in stale {
            prefetchTokens.removeValue(forKey: idx)?.cancel()
        }

        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let slideHeight = max(44, currentHeight - 20)
        let maxPx = max(ThumbnailCache.filmstripMaxPixelSize, Int(ceil(slideHeight * max(1.0, scale) * 1.65)))

        for idx in pfRange {
            guard activeCells[idx] == nil, prefetchTokens[idx] == nil else { continue }
            let slide = slides[idx]
            if ThumbnailCache.shared.cachedFilmstripCGImage(
                editedPath: slide.editedThumbPath,
                thumbPath: slide.thumbPath
            ) != nil {
                continue
            }
            if let token = ThumbnailCache.shared.loadFilmstripCGImage(
                editedPath: slide.editedThumbPath,
                thumbPath: slide.thumbPath,
                maxPixelSize: maxPx,
                isPrefetch: true,
                completion: { [weak self] _ in
                    MainActor.assumeIsolated {
                        _ = self?.prefetchTokens.removeValue(forKey: idx)
                    }
                }
            ) {
                prefetchTokens[idx] = token
            }
        }
    }

    private func cancelAllPrefetches() {
        for token in prefetchTokens.values {
            token.cancel()
        }
        prefetchTokens.removeAll()
    }

    private func hitTestSlideIndex(at pt: CGPoint) -> Int? {
        let count = slideFrames.count
        guard count > 0 else { return nil }
        var lo = 0
        var hi = count - 1
        while lo <= hi {
            let mid = (lo + hi) >> 1
            let frame = slideFrames[mid]
            if pt.x < frame.minX {
                hi = mid - 1
            } else if pt.x > frame.maxX {
                lo = mid + 1
            } else {
                return frame.contains(pt) ? mid : nil
            }
        }
        return nil
    }

    private func handleClick(at pt: CGPoint, modifiers: NSEvent.ModifierFlags) {
        guard let store,
              let idx = hitTestSlideIndex(at: pt),
              idx >= 0, idx < store.slides.count else {
            return
        }
        let photoID = store.slides[idx].id
        store.onSelectPhoto?(photoID, modifiers)
    }

    private func handleHover(at pt: CGPoint?) {
        let newHover = pt.flatMap { hitTestSlideIndex(at: $0) }
        guard newHover != hoveredIndex else { return }
        let oldHover = hoveredIndex
        hoveredIndex = newHover
        updateHoverCells(old: oldHover, new: newHover)
    }

    private func clearHover() {
        guard let old = hoveredIndex else { return }
        hoveredIndex = nil
        updateHoverCells(old: old, new: nil)
    }

    private func reevaluateHoverFromCurrentMouse() {
        guard let win = window else { return }
        let pt = documentView.convert(win.mouseLocationOutsideOfEventStream, from: nil)
        guard scrollView.documentVisibleRect.contains(pt) else {
            clearHover()
            return
        }
        handleHover(at: pt)
    }

    private func updateHoverCells(old: Int?, new: Int?) {
        guard let store else { return }
        let slides = store.slides
        let activeID = store.activePhotoID
        let selectedIDs = store.selectedPhotoIDs
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let old, let cell = activeCells[old], old >= 0, old < slides.count {
            let slide = slides[old]
            cell.updateVisualState(
                slide: slide,
                isActive: activeID == slide.id,
                isSelected: selectedIDs.contains(slide.id),
                isHovering: false,
                palette: palette
            )
        }
        if let new, let cell = activeCells[new], new >= 0, new < slides.count {
            let slide = slides[new]
            cell.updateVisualState(
                slide: slide,
                isActive: activeID == slide.id,
                isSelected: selectedIDs.contains(slide.id),
                isHovering: true,
                palette: palette
            )
        }
        CATransaction.commit()
    }
}
