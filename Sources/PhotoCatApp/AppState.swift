import AppKit
import CPhotoCatCore
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import Vision

struct ViewportTransform: Equatable {
    var scale: CGFloat = 1.0
    var offset: CGSize = .zero
}

/// Isolated observable for catalog card size so slider drags never re-render the sidebar/inspector/toolbar.
@MainActor
final class CatalogGridLayout: ObservableObject {
    @Published var cardSize: CGFloat = 184
}

struct GeoCorrectionContext: Identifiable, Sendable {
    let id = UUID()
    let photoID: Int64?
    let folderPath: String?
    let currentLocationLabel: String
    let selectedIDs: Set<Int64>
}

enum GeoCorrectionScope: String, CaseIterable, Identifiable, Sendable {
    case sameLocation = "Same Place"
    case sameFolder = "Same Folder"
    case selected = "Selected"
    case singlePhoto = "This Photo"
    var id: String { rawValue }
}

struct ResolvedGeoPlace: Identifiable, Hashable, Sendable {
    var id: String { "\(label)|\(Int((lat * 1000).rounded()))|\(Int((lon * 1000).rounded()))" }
    let lat: Double
    let lon: Double
    let country: String
    let city: String
    let label: String
}

/// Isolated 120fps viewport state so pinch-zoom and panning never re-render the rest of AppState.
@MainActor
final class CanvasViewport: ObservableObject {
    @Published var transform = ViewportTransform()
    @Published var showHUD: Bool = false
    @Published var activeZoomDirection: Int = 0 // +1 zooming in, -1 zooming out, 0 idle

    private var hudHideWork: DispatchWorkItem?
    private var pinchSettleWork: DispatchWorkItem?
    private var zoomDirClearWork: DispatchWorkItem?

    private func flashZoomDirection(_ dir: Int) {
        activeZoomDirection = dir
        zoomDirClearWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.activeZoomDirection = 0
        }
        zoomDirClearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26, execute: work)
    }

    var scale: CGFloat {
        get { transform.scale }
        set { transform = ViewportTransform(scale: newValue, offset: transform.offset) }
    }

    var offset: CGSize {
        get { transform.offset }
        set { transform = ViewportTransform(scale: transform.scale, offset: newValue) }
    }

    func clampPanOffset(_ offset: CGSize, scale: CGFloat, canvasSize: CGSize, fitSize: CGSize) -> CGSize {
        guard scale > 1.001, canvasSize.width > 0, canvasSize.height > 0, fitSize.width > 0, fitSize.height > 0 else {
            return .zero
        }
        let scaledW = fitSize.width * scale
        let scaledH = fitSize.height * scale
        let overX = max(0, (scaledW - canvasSize.width) / 2.0)
        let overY = max(0, (scaledH - canvasSize.height) / 2.0)
        let maxX = overX > 0 ? overX + min(24.0, overX * 0.25) : 0
        let maxY = overY > 0 ? overY + min(24.0, overY * 0.25) : 0
        return CGSize(
            width: min(max(offset.width, -maxX), maxX),
            height: min(max(offset.height, -maxY), maxY)
        )
    }

    static let minScale: CGFloat = 0.4
    static let maxScale: CGFloat = 64.0

    var isFit: Bool { abs(transform.scale - 1.0) <= 0.01 }
    var formattedZoomLabel: String { isFit ? "Fit" : "\(Int((transform.scale * 100).rounded()))%" }

    func setZoom(_ targetScale: CGFloat, anchor: CGPoint? = nil, canvasSize: CGSize = .zero, fitSize: CGSize = .zero, fromPinch: Bool = false) {
        let prevScale = transform.scale
        let newScale = min(max(targetScale, Self.minScale), Self.maxScale)
        if newScale > prevScale + 0.001 {
            flashZoomDirection(1)
        } else if newScale < prevScale - 0.001 {
            flashZoomDirection(-1)
        }
        if newScale <= 1.001 {
            let snappedScale: CGFloat = abs(newScale - 1.0) <= 0.001 ? 1.0 : newScale
            if transform.scale != snappedScale || transform.offset != .zero {
                transform = ViewportTransform(scale: snappedScale, offset: .zero)
            }
            flashHUD()
            if fromPinch {
                schedulePinchSettle()
            } else {
                pinchSettleWork?.cancel()
            }
            return
        }

        let currentScale = transform.scale
        let currentOffset = transform.offset
        let ratio = newScale / max(0.01, currentScale)
        let newOffset: CGSize
        if let anchor, canvasSize.width > 0, canvasSize.height > 0 {
            let relX = anchor.x - canvasSize.width / 2.0
            let relY = anchor.y - canvasSize.height / 2.0
            let raw = CGSize(
                width: relX - (relX - currentOffset.width) * ratio,
                height: relY - (relY - currentOffset.height) * ratio
            )
            newOffset = clampPanOffset(raw, scale: newScale, canvasSize: canvasSize, fitSize: fitSize)
        } else {
            let raw = CGSize(width: currentOffset.width * ratio, height: currentOffset.height * ratio)
            if canvasSize.width > 0 && fitSize.width > 0 {
                newOffset = clampPanOffset(raw, scale: newScale, canvasSize: canvasSize, fitSize: fitSize)
            } else {
                newOffset = raw
            }
        }
        transform = ViewportTransform(scale: newScale, offset: newOffset)
        flashHUD()
        if fromPinch {
            schedulePinchSettle()
        } else {
            pinchSettleWork?.cancel()
        }
    }

    func zoomToNormalizedRect(_ rect: CGRect, fillFraction: CGFloat = 0.48, canvasSize: CGSize, fitSize: CGSize) {
        guard canvasSize.width > 1, canvasSize.height > 1, fitSize.width > 1, fitSize.height > 1 else { return }
        pinchSettleWork?.cancel()
        let fw = max(0.02, rect.width * fitSize.width)
        let fh = max(0.02, rect.height * fitSize.height)
        let scaleX = (canvasSize.width * fillFraction) / fw
        let scaleY = (canvasSize.height * fillFraction) / fh
        let targetScale = min(Self.maxScale, max(2.2, min(scaleX, scaleY)))
        let scaledW = fitSize.width * targetScale
        let scaledH = fitSize.height * targetScale
        let rawOffset = CGSize(
            width: (0.5 - rect.midX) * scaledW,
            height: (0.5 - rect.midY) * scaledH
        )
        let clamped = clampPanOffset(rawOffset, scale: targetScale, canvasSize: canvasSize, fitSize: fitSize)
        transform = ViewportTransform(scale: targetScale, offset: clamped)
        flashHUD()
    }

    func panBy(dx: CGFloat, dy: CGFloat, canvasSize: CGSize, fitSize: CGSize) {
        guard transform.scale > 1.001 else { return }
        let raw = CGSize(width: transform.offset.width + dx, height: transform.offset.height + dy)
        let clamped = clampPanOffset(raw, scale: transform.scale, canvasSize: canvasSize, fitSize: fitSize)
        if clamped != transform.offset {
            transform = ViewportTransform(scale: transform.scale, offset: clamped)
        }
    }

    func resetZoom() {
        let prevScale = transform.scale
        pinchSettleWork?.cancel()
        transform = ViewportTransform(scale: 1.0, offset: .zero)
        if prevScale > 1.01 {
            flashZoomDirection(-1)
        } else if prevScale < 0.99 {
            flashZoomDirection(1)
        }
        flashHUD()
    }

    /// Single-click / smart-zoom loupe toggle: Fit -> 200% anchored at click point; zoomed -> Fit.
    /// Clears `activeZoomDirection` immediately so the loupe cursor flips between `+` and `-` without delay.
    func toggleLoupeZoom(
        anchor: CGPoint? = nil,
        canvasSize: CGSize = .zero,
        fitSize: CGSize = .zero,
        zoomLevel: CGFloat = 2.0
    ) {
        zoomDirClearWork?.cancel()
        if isFit {
            setZoom(zoomLevel, anchor: anchor, canvasSize: canvasSize, fitSize: fitSize, fromPinch: false)
        } else {
            resetZoom()
        }
        zoomDirClearWork?.cancel()
        if activeZoomDirection != 0 {
            activeZoomDirection = 0
        }
    }

    func flashHUD() {
        if !showHUD {
            showHUD = true
        }
        hudHideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            withAnimation(.easeOut(duration: 0.25)) {
                self?.showHUD = false
            }
        }
        hudHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3, execute: work)
    }

    private func schedulePinchSettle() {
        pinchSettleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if abs(self.transform.scale - 1.0) > 0.001 && abs(self.transform.scale - 1.0) < 0.04 {
                withAnimation(.spring(response: 0.18, dampingFraction: 0.88)) {
                    self.transform = ViewportTransform(scale: 1.0, offset: .zero)
                }
            }
        }
        pinchSettleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }
}

@MainActor
final class PreviewThumbStore: ObservableObject {
    @Published var presetPreviews: [Int64: CGImage] = [:]
    @Published var rsfnetPreviews: [Int32: CGImage] = [:]
}

/// High-frequency display state isolated from AppState so 60fps canvas/hover/histogram updates never rebuild unrelated views.
@MainActor
final class RenderDisplayStore: ObservableObject {
    @Published var renderedImage: CGImage?
    @Published var originalImage: CGImage?
    @Published var hoverPreviewImage: CGImage?
    @Published var hoverPreviewKey: String?
    @Published var activeFilterWash: FilterWashTransition?
    @Published var histogram = HistogramData()
    @Published var vectorscope = VectorscopeData()
    @Published var holdCompareOriginal = false
}

enum SpeedEditParam: String, CaseIterable, Identifiable {
    case exposure = "Exposure"
    case temperature = "Temperature"
    case tint = "Tint"
    case contrast = "Contrast"
    case saturation = "Saturation"
    case vibrance = "Vibrance"
    case highlights = "Highlights"
    case shadows = "Shadows"

    var id: String { rawValue }

    static func from(keyCode: UInt16) -> SpeedEditParam? {
        switch keyCode {
        case 0x0E: return .exposure     // E
        case 0x0D: return .temperature  // W
        case 0x11: return .tint         // T
        case 0x28: return .contrast     // K
        case 0x01: return .saturation   // S
        case 0x09: return .vibrance     // V
        case 0x04: return .highlights   // H
        case 0x02: return .shadows      // D
        default: return nil
        }
    }

    var keyLabel: String {
        switch self {
        case .exposure: return "E"
        case .temperature: return "W"
        case .tint: return "T"
        case .contrast: return "K"
        case .saturation: return "S"
        case .vibrance: return "V"
        case .highlights: return "H"
        case .shadows: return "D"
        }
    }

    func formattedValue(from params: pc_edit_params_t) -> String {
        switch self {
        case .exposure: return String(format: "%+.2f EV", params.exposure)
        case .temperature: return String(format: "%+.0f", params.temperature)
        case .tint: return String(format: "%+.0f", params.tint)
        case .contrast: return String(format: "%+.0f", params.contrast)
        case .saturation: return String(format: "%+.0f", params.saturation)
        case .vibrance: return String(format: "%+.0f", params.vibrance)
        case .highlights: return String(format: "%+.0f", params.highlights)
        case .shadows: return String(format: "%+.0f", params.shadows)
        }
    }
}

struct CatalogDateSection: Identifiable, Equatable {
    let key: String
    let title: String
    let photos: [PhotoItem]
    var id: String { key }

    private static let monthNames = ["Jan", "Feb", "Mar", "Apr", "May", "Jun",
                                     "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    static func formatDayTitle(_ dayKey: String) -> String {
        let parts = dayKey.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              month >= 1, month <= 12,
              day >= 1, day <= 31 else {
            return "Undated"
        }
        return "\(monthNames[month - 1]) \(day), \(year)"
    }

    static func build(from photos: [PhotoItem]) -> [CatalogDateSection] {
        var order: [String] = []
        var buckets: [String: [PhotoItem]] = [:]
        for photo in photos {
            let key = photo.dateTaken.count >= 10 ? String(photo.dateTaken.prefix(10)) : ""
            if buckets[key] == nil {
                order.append(key)
                buckets[key] = []
            }
            buckets[key]?.append(photo)
        }
        return order.map { key in
            CatalogDateSection(key: key, title: formatDayTitle(key), photos: buckets[key] ?? [])
        }
    }
}

/// Isolated progress state for background batch jobs so progress ticks never invalidate CatalogView.
@MainActor
final class BatchProgressState: ObservableObject {
    @Published var aiMagicRunning = false
    @Published var aiMagicProgress = 0
    @Published var aiMagicTotal = 0
    @Published var aiMagicStatus = ""
}

@MainActor
final class AppState: ObservableObject {
    // Workspace
    private var sidebarBeforePhotoView: Bool = true
    @Published var mode: WorkspaceMode = .catalog {
        didSet {
            if oldValue == .catalog && mode != .catalog {
                sidebarBeforePhotoView = showSidebar
                if showSidebar {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showSidebar = false
                    }
                }
            } else if oldValue != .catalog && mode == .catalog {
                if showSidebar != sidebarBeforePhotoView {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showSidebar = sidebarBeforePhotoView
                    }
                }
            }
            if mode != .catalog {
                if renderedImage == nil || oldValue == .catalog || isCropToolExpanded {
                    scheduleRender()
                }
                let targetMode = mode
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.mode == targetMode else { return }
                    if targetMode == .edit {
                        self.resignTextFocus()
                        self.generateRSFNetPreviewsIfNeeded()
                        self.generatePresetPreviewsIfNeeded()
                    }
                }
            }
            if mode != .edit {
                isCropToolExpanded = false
                isPlacingVignetteCenter = false
                isPlacingSunCenter = false
                isDodgeBurnActive = false
                isPickingWB = false
            }
        }
    }
    let displayStore = RenderDisplayStore()
    @Published var showBeforeAfterSplit = false
    @Published var splitPosition: CGFloat = 0.5
    var holdCompareOriginal: Bool {
        get { displayStore.holdCompareOriginal }
        set { displayStore.holdCompareOriginal = newValue }
    }
    @Published var showClippingOverlay = false {
        didSet {
            if oldValue != showClippingOverlay {
                scheduleRender(interactive: false)
            }
        }
    }
    @Published var showSidebar = true
    @Published var showInspector = true
    @Published var showSettingsPopover = false
    @Published var colorScheme: PCColorScheme = PCThemeStore.shared.scheme
    @Published var showFilmstrip = true
    @Published var hapticsEnabled: Bool = PCHaptics.isEnabled {
        didSet {
            guard oldValue != hapticsEnabled else { return }
            PCHaptics.isEnabled = hapticsEnabled
            if hapticsEnabled {
                PCHaptics.alignment()
            }
        }
    }

    func setColorScheme(_ scheme: PCColorScheme) {
        PCThemeStore.shared.select(scheme)
        colorScheme = scheme
    }
    @Published var isPickingWB = false
    @Published var requestedExpandTool: UInt32? = nil
    @Published var snapshots: [SnapshotItem] = []
    @Published var paletteSwatches: [PaletteSwatch] = []
    @Published var locations: [LocationItem] = []
    @Published var trips: [TripItem] = []
    @Published var isOrganizingGeo = false
    @Published var geoProgress = 0
    @Published var geoTotal = 0
    @Published var geoStatusText = ""
    @Published var geoPrototypeCount = 0
    @Published var geoCorrectionContext: GeoCorrectionContext? = nil
    @Published var aiCategories: [AIGroupItem] = []
    @Published var aiSummary = AISummary()
    @Published var showAICatalogSheet = false
    @Published var isOrganizingAI = false
    @Published var aiOrganizeProgress = 0
    @Published var aiOrganizeTotal = 0
    @Published var aiOrganizeStatus = ""
    @Published var showAIMagicSheet = false
    let batchProgress = BatchProgressState()
    var isRunningAIMagic: Bool {
        get { batchProgress.aiMagicRunning }
        set { batchProgress.aiMagicRunning = newValue }
    }
    var aiMagicProgress: Int {
        get { batchProgress.aiMagicProgress }
        set { batchProgress.aiMagicProgress = newValue }
    }
    var aiMagicTotal: Int {
        get { batchProgress.aiMagicTotal }
        set { batchProgress.aiMagicTotal = newValue }
    }
    var aiMagicStatus: String {
        get { batchProgress.aiMagicStatus }
        set { batchProgress.aiMagicStatus = newValue }
    }
    @Published var aiMagicOptions = AIMagicOptions()
    @Published var lastAIMagicReport: AIMagicReport?
    private var aiMagicTask: Task<Void, Never>?
    @Published var aiCriteria = AICatalogCriteria()
    private var aiCatalogTask: Task<Void, Never>?
    @Published var showMapSheet = false
    @Published var hasGeoCLIP = false
    private var geoTask: Task<Void, Never>?
    let viewport = CanvasViewport()
    let zoomTiles = ZoomTileStore()
    let shortcutHints = ShortcutHintState()
    private var selectionKeyMonitor: Any?
    var zoomScale: CGFloat {
        get { viewport.scale }
        set { viewport.scale = newValue }
    }
    var zoomOffset: CGSize {
        get { viewport.offset }
        set { viewport.offset = newValue }
    }
    var showZoomHUD: Bool {
        get { viewport.showHUD }
        set { viewport.showHUD = newValue }
    }
    @Published var isCropToolExpanded = false {
        didSet {
            if oldValue != isCropToolExpanded {
                scheduleRender()
            }
        }
    }
    @Published var isPlacingVignetteCenter = false
    @Published var isPlacingSunCenter = false
    @Published var isDodgeBurnActive = false
    @Published var dodgeBurnMode: Int = 0 // 0=Lighten, 1=Darken, 2=Erase
    @Published var dodgeBurnBrushSize: Double = 28
    @Published var dodgeBurnStrength: Double = 35

    // Pro Tools (HDR, Masks, Lens Blur, GenErase, Point Color, Speed Edit)
    @Published var hdrDisplayEnabled = false {
        didSet {
            if oldValue != hdrDisplayEnabled {
                scheduleRender(interactive: false)
            }
        }
    }
    @Published var activeMaskIndex: Int? = nil
    @Published var isPaintingMask = false
    @Published var maskBrushSize: Double = 36
    @Published var maskBrushErase = false
    @Published var showMaskOverlay = false {
        didSet {
            if showMaskOverlay {
                refreshMaskOverlay()
            } else {
                maskOverlayImage = nil
            }
        }
    }
    @Published var maskOverlayImage: CGImage? = nil
    @Published var isPickingLensFocus = false
    @Published var isErasingObjects = false
    @Published var eraseBrushSize: Double = 28
    @Published var isPickingPointColor = false
    @Published var activePointColorSlot: Int = 0
    @Published var activeSpeedEdit: SpeedEditParam? = nil
    @Published var isRunningSuperRes = false
    private var speedEditKeyCode: UInt16? = nil
    private var speedEditDidChange = false

    // Catalog
    private(set) var catalogDateSections: [CatalogDateSection] = []
    private var cachedFilmstripPhotos: [PhotoItem] = []
    let filmstripStore = FilmstripStore()

    private func rebuildFilmstripPhotos() {
        switch filmstripFilter {
        case .all: cachedFilmstripPhotos = photos
        case .picks: cachedFilmstripPhotos = photos.filter { $0.flag == 1 }
        case .rated: cachedFilmstripPhotos = photos.filter { $0.rating >= 3 }
        case .unflagged: cachedFilmstripPhotos = photos.filter { $0.flag == 0 && $0.rating == 0 }
        }
        filmstripStore.updateSlides(from: cachedFilmstripPhotos, filter: filmstripFilter)
    }

    @Published var photos: [PhotoItem] = [] {
        didSet {
            catalogDateSections = CatalogDateSection.build(from: photos)
            rebuildFilmstripPhotos()
        }
    }
    @Published var folders: [FolderItem] = []
    @Published var albums: [AlbumItem] = []
    @Published var counts = SidebarCounts()
    @Published var activeView: LibraryView = .all
    @Published var searchText = ""
    @Published var minRating = 0
    @Published var flagFilter = -2
    @Published var rawOnly = false
    @Published var editedOnly = false
    @Published var sortField: SortField = .dateTaken
    @Published var sortDesc = true
    let catalogGrid = CatalogGridLayout()
    var gridCardSize: CGFloat {
        get { catalogGrid.cardSize }
        set { catalogGrid.cardSize = newValue }
    }
    @Published var catalogOriginalAspect: Bool = true
    @Published var thumbnailRevision: Int = 0 {
        didSet { filmstripStore.setThumbnailRevision(thumbnailRevision) }
    }
    private var didRepairPortraitThumbs = false

    @Published var selectedPhotoIDs: Set<Int64> = [] {
        didSet { filmstripStore.setSelectedPhotoIDs(selectedPhotoIDs) }
    }
    @Published var activePhotoID: Int64? {
        didSet { filmstripStore.setActivePhotoID(activePhotoID) }
    }
    private var selectionAnchorID: Int64?

    // Editing
    @Published var editParams: pc_edit_params_t = .makeDefault()
    var originalImage: CGImage? {
        get { displayStore.originalImage }
        set { displayStore.originalImage = newValue }
    }
    var renderedImage: CGImage? {
        get { displayStore.renderedImage }
        set { displayStore.renderedImage = newValue }
    }
    private(set) var renderedProxyImage: ManagedImage?
    var activeFilterWash: FilterWashTransition? {
        get { displayStore.activeFilterWash }
        set { displayStore.activeFilterWash = newValue }
    }
    private var pendingFilterWash: (fromImage: CGImage, direction: Float)?
    private var filterWashCounter: UInt64 = 0
    var histogram: HistogramData {
        get { displayStore.histogram }
        set { displayStore.histogram = newValue }
    }
    @Published var sceneAnalysis: SceneAnalysis?
    @Published var isLoadingPhoto = false
    @Published var isImporting = false
    @Published var importProcessed = 0
    @Published var importTotal = 0
    @Published var importCurrentFile = ""
    @Published var isExporting = false
    @Published var exportProgress: Double = 0
    @Published var exportCurrentIndex: Int = 0
    @Published var exportTotalCount: Int = 0
    @Published var exportScope: ExportScope = .active
    @Published var statusMessage: String?
    private var importTask: Task<Void, Never>?

    // Pro Photographer Workflow (Focus Mask, Auto-Advance Culling, Compare, Sync)
    @Published var showFocusMask: Bool = false {
        didSet {
            scheduleRender(interactive: false)
            refreshCompareCandidateRender()
        }
    }
    @Published var autoAdvanceCulling: Bool = false
    @Published var triageToast: TriageToast? = nil
    @Published var filmstripFilter: FilmstripFilter = .all {
        didSet {
            rebuildFilmstripPhotos()
        }
    }
    @Published var isCompareMode: Bool = false
    @Published var compareCandidateID: Int64? = nil
    @Published var compareCandidateImage: CGImage? = nil
    @Published var compareCandidateLoading: Bool = false
    @Published var showSyncSheet: Bool = false
    @Published var syncMask: EditSyncMask = .defaultPaste
    @Published var syncMatchExposure: Bool = false
    @Published var isSyncingEdits: Bool = false
    private var triageToastWork: DispatchWorkItem?
    private var compareGeneration = 0

    // Presets & AI Neural Styles
    let thumbStore = PreviewThumbStore()
    @Published var presets: [PresetItem] = []
    @Published var recommendedPresetIDs: [Int64] = []
    @Published var aiAvailable = false
    @Published var aiHas3DLUT = false
    @Published var hasRSFNet = false
    @Published var availablePrimaryRetouchStyles: [RSFNetStyle] = []
    @Published var availableComparisonRetouchStyles: [RSFNetStyle] = []
    var hoverPreviewImage: CGImage? {
        get { displayStore.hoverPreviewImage }
        set { displayStore.hoverPreviewImage = newValue }
    }
    var hoverPreviewKey: String? {
        get { displayStore.hoverPreviewKey }
        set { displayStore.hoverPreviewKey = newValue }
    }
    private var hoverPreviewCache: [String: CGImage] = [:]
    private var hoverPreviewTask: Task<Void, Never>?
    private var hoverExitTask: Task<Void, Never>?
    private var rsfnetFittedCache: [Int32: pc_edit_params_t] = [:]
    private var preAIRetouchParams: pc_edit_params_t?
    @Published var isRunningVLM = false
    @Published var vlmStatusText = ""
    @Published var vlmPrompt = ""
    @Published var vlmResult: VLMRetouchPlan?
    private var vlmTask: Task<Void, Never>?
    private var activeLoadTask: Task<Void, Never>?
    private var rawUpgradeTask: Task<Void, Never>?
    private var fullRawLoadedPhotoID: Int64?
    private var portraitAnalysisTask: Task<Void, Never>?
    private var portraitReportCache: [Int64: PortraitReport] = [:]
    @Published var portraitReport: PortraitReport? {
        didSet {
            // A face changes which presets fit
            if (oldValue?.faces.isEmpty ?? true) != (portraitReport?.faces.isEmpty ?? true) { recomputeRecommendations() }
        }
    }
    /// False until the first catalog load finishes, so an existing library never flashes "No Photos"
    @Published private(set) var hasLoadedCatalog = false
    @Published var showFilterPopover = false
    @Published var pendingBulkAction: BulkAction?
    @Published var showPortraitAnnotations = true
    @Published var hoveredPortraitSuggestion: PortraitSuggestionKind?
    private var rsfnetPreviewTask: Task<Void, Never>?
    private var presetPreviewTask: Task<Void, Never>?
    @Published var aiSceneSummary: String?
    @Published var aiScenePills: [String] = []
    @Published var aiStyleParams: [Int32: pc_edit_params_t] = [:]
    @Published var aiStylePreviews: [Int32: CGImage] = [:]
    @Published var aiFiveKPreview: CGImage?
    @Published var aiFiveKCubePath: String?
    @Published var activeAIStyleID: Int32?
    @Published var activeAIFiveK = false
    @Published var isRunningAI = false
    @Published var activePresetID: Int64 = 0
    @Published var activePresetBase: pc_edit_params_t?
    @Published var presetAmount: Float = 1.0
    @Published var showSavePresetSheet = false
    @Published var showExportSheet = false
    @Published var exportSettings = ExportSettings()

    // Undo / Redo & Clipboard
    @Published private(set) var undoStack: [pc_edit_params_t] = []
    @Published private(set) var redoStack: [pc_edit_params_t] = []
    @Published var clipboardParams: pc_edit_params_t?
    private var clipboardPresetID: Int64 = 0
    private var clipboardPresetAmount: Float = 1.0
    private var lastCommittedParams: pc_edit_params_t = .makeDefault()

    /// Undo history of photos other than the open one, for this app run
    private struct EditHistory {
        var undo: [pc_edit_params_t]
        var redo: [pc_edit_params_t]
        var current: pc_edit_params_t
    }
    private var editHistories: [Int64: EditHistory] = [:]
    private var editHistoryOrder: [Int64] = []
    private var historyPhotoID: Int64?

    struct BatchEdit: Sendable {
        let photoID: Int64
        let before: pc_edit_params_t
        let after: pc_edit_params_t
        let beforePreset: (id: Int64, amount: Float)
        let afterPreset: (id: Int64, amount: Float)
    }
    /// An edit of the open photo that also changed other photos. `depth` is its place in the undo stack,
    /// so stepping back or forward over it moves the other photos too.
    private struct BatchStep {
        let photoID: Int64
        var depth: Int
        let work: Task<[BatchEdit], Never>
    }
    private var batchSteps: [BatchStep] = []
    private var lastCommitAddedStep = false
    private(set) var batchHistoryTask: Task<Void, Never>?

    let catalog: CatalogBridge

    // Internal rendering state (dual-resolution proxies for 60fps sliders)
    private struct CachedPreview: @unchecked Sendable {
        let fast: ManagedImage
        let interactive: ManagedImage
        let preset: ManagedImage
        let originalCG: CGImage?
        let scene: SceneAnalysis
        let palette: [PaletteSwatch]
    }
    private var previewCache: [Int64: CachedPreview] = [:]
    private var previewCacheOrder: [Int64] = []
    private let maxPreviewCache = 8
    private var prefetchTask: Task<Void, Never>?

    private var workingProxy: ManagedImage?
    private var interactiveProxy: ManagedImage?
    private var presetProxy: ManagedImage?
    private(set) var proxyPhotoID: Int64?
    private let renderQueue = DispatchQueue(label: "com.photocat.render", qos: .userInteractive)
    private let previewQueue = DispatchQueue(label: "com.photocat.presetpreview", qos: .utility)
    private var isRendering = false
    private var renderDirty = false
    private var renderDirtyInteractive = false
    private var highResWorkItem: DispatchWorkItem?
    private var saveWorkItem: DispatchWorkItem?
    private var pendingSave: PendingSave?
    private var lastPersisted: (id: Int64, params: pc_edit_params_t)?
    private var terminateObserver: NSObjectProtocol?
    private var refreshRunning: Task<Void, Never>?
    private var refreshQueued: Task<Void, Never>?
    private var searchDebounce: Task<Void, Never>?
    private var pendingImports: [[URL]] = []
    private var editedThumbTask: Task<Void, Never>?
    private var editedThumbsDirty = false
    @Published var catalogError: String?
    /// Survives a restart, so the last AI Magic run can still be reverted
    @Published private(set) var aiMagicUndo: AIMagicUndoLog?
    private var aiMagicUndoURL: URL {
        catalog.dbURL.deletingLastPathComponent().appendingPathComponent("ai_magic_undo.json")
    }

    private struct PendingSave {
        let id: Int64
        let params: pc_edit_params_t
        let presetID: Int64
        let presetAmount: Float
    }
    private var previewGeneration = 0
    private var rsfnetPreviewRequestedGen = -1
    private var userModifiedDuringLoad = false
    private var lastPhotoSwitchTime: CFTimeInterval = 0
    private var deferredSecondaryWorkTask: Task<Void, Never>?

    var filmstripPhotos: [PhotoItem] {
        cachedFilmstripPhotos
    }

    var compareCandidatePhoto: PhotoItem? {
        guard let id = compareCandidateID else { return nil }
        return photos.first(where: { $0.id == id })
    }

    var activePhoto: PhotoItem? {
        guard let id = activePhotoID else { return nil }
        return photos.first(where: { $0.id == id })
    }

    var activePresetName: String {
        if activeAIFiveK { return "AI FiveK 3D LUT" }
        if let ai = activeAIStyleID, let st = AIStyle(rawValue: ai) { return st.title }
        if activePresetID == 0 { return "Custom" }
        return presets.first(where: { $0.id == activePresetID })?.name ?? "Preset"
    }

    var hasActiveLook: Bool {
        activePresetBase != nil && (activePresetID != 0 || activeAIStyleID != nil || activeAIFiveK)
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    init(catalog: CatalogBridge = CatalogBridge(), autoBootstrap: Bool = true) {
        self.catalog = catalog
        catalog.onSaveFailed = { [weak self] in
            self?.flashStatus("Couldn't save edits: the catalog database is not writable")
        }
        if !catalog.isOpen {
            catalogError = "PhotoCat couldn't open its catalog at \(catalog.dbURL.path). Your photos are untouched, but nothing you do now will be saved. Check free disk space and folder permissions, then reopen the app."
        }
        aiMagicUndo = AIMagicUndoLog.load(from: aiMagicUndoURL)
        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.flushPendingEdits() }
        }
        filmstripStore.onSelectPhoto = { [weak self] photoID, mods in
            guard let self else { return }
            let list = self.filmstripPhotos.isEmpty ? self.photos : self.filmstripPhotos
            guard let photo = list.first(where: { $0.id == photoID })
                    ?? self.photos.first(where: { $0.id == photoID }) else { return }
            self.selectPhoto(
                photo,
                extendSelection: mods.contains(.command),
                rangeSelection: mods.contains(.shift),
                orderedList: list
            )
        }
        filmstripStore.onNavigateDelta = { [weak self] delta in
            self?.navigatePhoto(delta: delta)
        }
        guard autoBootstrap else { return }
        shortcutHints.startMonitoring()
        startSelectionShortcutMonitoring()
        Task {
            // Photos first: starting the models takes seconds and the grid does not need them
            await refreshCatalog()
            await refreshPresets()
            if counts.all > 0 { await catalog.backup(onlyIfNoneToday: true) }
        }
        Task {
            let ok = await Task.detached(priority: .userInitiated) {
                AIEngine.initializeIfNeeded()
            }.value
            aiAvailable = ok && AIEngine.isAvailable
            aiHas3DLUT = AIEngine.has3DLUTModel
            hasGeoCLIP = AIEngine.hasGeoCLIP
            hasRSFNet = AIEngine.hasRSFNet
            availablePrimaryRetouchStyles = RSFNetStyle.primaryCases
            availableComparisonRetouchStyles = RSFNetStyle.comparisonCases
            // A photo opened while the models were loading still needs its look previews
            if mode != .catalog { generateRSFNetPreviewsIfNeeded() }
        }
    }

    // MARK: - Catalog Loading & Filtering

    /// Reloads the sidebar and grid. Calls that arrive during a reload share one follow-up reload.
    func refreshCatalog() async {
        if let queued = refreshQueued {
            await queued.value
            return
        }
        let previous = refreshRunning
        let task = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            self.refreshRunning = self.refreshQueued
            self.refreshQueued = nil
            await self.reloadCatalog()
        }
        refreshQueued = task
        await task.value
    }

    /// Search field: reload once typing pauses
    func searchTextChanged() {
        searchDebounce?.cancel()
        searchDebounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            await self?.refreshCatalog()
        }
    }

    /// Renders missing thumbnails of edited photos in the background, one at a time
    private func updateEditedThumbnails() {
        guard editedThumbTask == nil else {
            editedThumbsDirty = true
            return
        }
        let activeID = activePhotoID
        guard !photos.filter(\.isEdited).isEmpty else { return }
        editedThumbsDirty = false
        let cat = catalog
        editedThumbTask = Task { [weak self] in
            // Ensure queued saveEdits + dropEditedThumb finish before checking disk mtimes
            await cat.waitForPendingWritesAsync()
            guard let self else { return }
            let edited = self.photos.filter(\.isEdited)
            let missing = await Task.detached(priority: .utility) {
                edited
                    .filter { CatalogBridge.needsEditedThumbnail($0) }
                    .sorted { ($0.id == activeID ? 0 : 1) < ($1.id == activeID ? 0 : 1) }
            }.value
            var fresh = 0
            for photo in missing {
                while self.filmstripStore.isUserScrolling {
                    try? await Task.sleep(for: .milliseconds(60))
                    if Task.isCancelled { break }
                }
                if Task.isCancelled { break }
                let ok = await Task.detached(priority: .utility) {
                    await cat.renderEditedThumbnail(for: photo)
                }.value
                if ok { fresh += 1 }
                if ok && (photo.id == activeID || fresh == 8) {
                    fresh = 0
                    self.thumbnailRevision += 1
                }
            }
            if fresh > 0 { self.thumbnailRevision += 1 }
            self.editedThumbTask = nil
            if self.editedThumbsDirty { self.updateEditedThumbnails() }
        }
    }

    private func reloadCatalog() async {
        async let sidebarTask = catalog.fetchSidebarData()
        async let geoTask = catalog.fetchLocationsAndTrips()
        async let protoTask = catalog.geoPrototypeCount()
        async let aiTask = catalog.fetchAIData()
        async let itemsTask = catalog.fetchPhotos(
            view: activeView,
            search: searchText,
            minRating: minRating,
            flagFilter: flagFilter,
            rawOnly: rawOnly,
            editedOnly: editedOnly,
            sortField: sortField,
            sortDesc: sortDesc
        )

        let (c, f, a) = await sidebarTask
        let (locs, trps) = await geoTask
        let pCount = await protoTask
        let (aiCats, aiSum) = await aiTask
        let items = await itemsTask

        if counts != c { counts = c }
        if folders != f { folders = f }
        if albums != a { albums = a }
        if locations != locs { locations = locs }
        if trips != trps { trips = trps }
        if geoPrototypeCount != pCount { geoPrototypeCount = pCount }
        if aiCategories != aiCats { aiCategories = aiCats }
        if aiSummary != aiSum { aiSummary = aiSum }
        if photos != items { photos = items }
        if !hasLoadedCatalog { hasLoadedCatalog = true }
        let visibleIDs = Set(items.map(\.id))
        selectedPhotoIDs = selectedPhotoIDs.intersection(visibleIDs)
        if let anchor = selectionAnchorID, !visibleIDs.contains(anchor) {
            selectionAnchorID = nil
        }
        if activePhotoID.map({ !visibleIDs.contains($0) }) ?? true {
            // Never leave the previous photo's edits attached to the new active one
            flushSave()
            activePhotoID = items.first?.id
            if let first = items.first {
                loadActivePhoto(first)
            }
        }
        updateEditedThumbnails()
        repairMisorientedThumbnailsIfNeeded()
    }

    private func repairMisorientedThumbnailsIfNeeded() {
        guard !didRepairPortraitThumbs, !photos.isEmpty else { return }
        let portraitTargets = photos
            .filter { $0.height > $0.width && !$0.thumbPath.isEmpty }
            .map { (path: $0.path, thumbPath: $0.thumbPath) }
        guard !portraitTargets.isEmpty else {
            didRepairPortraitThumbs = true
            return
        }
        didRepairPortraitThumbs = true

        Task.detached(priority: .utility) { [weak self] in
            var repaired = 0
            for item in portraitTargets {
                let turl = URL(fileURLWithPath: item.thumbPath)
                var needsRegen = false
                if let src = CGImageSourceCreateWithURL(turl as CFURL, nil),
                   let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                   let pw = props[kCGImagePropertyPixelWidth] as? Int,
                   let ph = props[kCGImagePropertyPixelHeight] as? Int {
                    if pw > ph {
                        needsRegen = true
                    }
                } else {
                    needsRegen = true
                }
                guard needsRegen,
                      let img = ManagedImage.loadThumbnail(path: item.path, maxDim: 480) else { continue }
                let opts = pc_export_options_t(
                    format: Int32(PC_EXPORT_JPEG),
                    quality: 86,
                    bit_depth: 8,
                    resize_mode: Int32(PC_RESIZE_NONE),
                    resize_value: 0,
                    color_space: Int32(PC_CS_SRGB)
                )
                if img.export(to: item.thumbPath, options: opts) == PC_OK {
                    ThumbnailCache.shared.remove(forPath: item.thumbPath)
                    repaired += 1
                    if repaired % 12 == 0 {
                        await MainActor.run { [weak self] in
                            self?.thumbnailRevision += 1
                        }
                    }
                }
            }
            if repaired > 0 {
                await MainActor.run { [weak self] in
                    self?.thumbnailRevision += 1
                }
            }
        }
    }

    func refreshPresets() async {
        presets = await catalog.fetchPresets()
        recomputeRecommendations()
        if mode == .edit {
            generatePresetPreviewsIfNeeded()
        }
    }

    func selectView(_ view: LibraryView) {
        resignTextFocus()
        activeView = view
        if mode != .catalog {
            mode = .catalog
        }
        Task { await refreshCatalog() }
    }

    func selectPhoto(
        _ photo: PhotoItem,
        openIn mode: WorkspaceMode? = nil,
        extendSelection: Bool = false,
        rangeSelection: Bool = false,
        orderedList: [PhotoItem]? = nil
    ) {
        resignTextFocus()
        var nextActive: PhotoItem? = photo

        if rangeSelection {
            let list = orderedList ?? photos
            let anchorID = selectionAnchorID ?? activePhotoID ?? photo.id
            if let aIdx = list.firstIndex(where: { $0.id == anchorID }),
               let pIdx = list.firstIndex(where: { $0.id == photo.id }) {
                let lo = min(aIdx, pIdx)
                let hi = max(aIdx, pIdx)
                let rangeIDs = Set(list[lo...hi].map(\.id))
                if extendSelection {
                    selectedPhotoIDs.formUnion(rangeIDs)
                } else {
                    selectedPhotoIDs = rangeIDs
                }
            } else {
                selectedPhotoIDs = [photo.id]
                selectionAnchorID = photo.id
            }
        } else if extendSelection {
            selectionAnchorID = photo.id
            if selectedPhotoIDs.contains(photo.id) {
                selectedPhotoIDs.remove(photo.id)
                if activePhotoID == photo.id {
                    let list = orderedList ?? photos
                    nextActive = list.first(where: { selectedPhotoIDs.contains($0.id) })
                } else {
                    nextActive = nil
                }
            } else {
                selectedPhotoIDs.insert(photo.id)
            }
        } else if mode == .edit && selectedPhotoIDs.count > 1 && selectedPhotoIDs.contains(photo.id) {
            selectionAnchorID = photo.id
        } else {
            selectedPhotoIDs = [photo.id]
            selectionAnchorID = photo.id
        }

        if let m = mode {
            self.mode = m
        }
        if let target = nextActive {
            if activePhotoID != target.id {
                flushSave()
                activePhotoID = target.id
                loadActivePhoto(target)
            } else if proxyPhotoID != target.id && !isLoadingPhoto {
                loadActivePhoto(target)
            } else if self.mode != .catalog {
                ensureActivePhotoLoaded()
            }
        }
    }

    func togglePhotoSelection(_ photo: PhotoItem) {
        selectPhoto(photo, extendSelection: true, rangeSelection: false)
    }

    var hasModalOverlay: Bool {
        showExportSheet || showSavePresetSheet || showSyncSheet || showMapSheet
            || showAIMagicSheet || showAICatalogSheet || pendingBulkAction != nil
            || (NSApp?.keyWindow?.sheetParent != nil)
    }

    static func isEditableTextResponder(_ responder: NSResponder?) -> Bool {
        if let tv = responder as? NSTextView {
            return tv.isEditable
        }
        if let tf = responder as? NSTextField {
            return tf.isEditable
        }
        return false
    }

    static func isVisibleEditableTextResponder(_ responder: NSResponder?) -> Bool {
        if let tv = responder as? NSTextView {
            return tv.isEditable && !tv.isHiddenOrHasHiddenAncestor
        }
        if let tf = responder as? NSTextField {
            return tf.isEditable && !tf.isHiddenOrHasHiddenAncestor
        }
        return false
    }

    static func hasNonEmptyEditableTextFocus(_ responder: NSResponder?) -> Bool {
        if let tv = responder as? NSTextView {
            return tv.isEditable && !tv.string.isEmpty && !tv.isHiddenOrHasHiddenAncestor
        }
        if let tf = responder as? NSTextField {
            return tf.isEditable && !tf.stringValue.isEmpty && !tf.isHiddenOrHasHiddenAncestor
        }
        return false
    }

    func resignTextFocus() {
        guard let win = NSApp?.keyWindow, Self.isEditableTextResponder(win.firstResponder) else { return }
        win.makeFirstResponder(nil)
    }

    @discardableResult
    func handleSelectAllShortcut() -> Bool {
        handleSelectAllShortcut(firstResponder: NSApp?.keyWindow?.firstResponder)
    }

    @discardableResult
    func handleSelectAllShortcut(firstResponder: NSResponder?) -> Bool {
        if Self.hasNonEmptyEditableTextFocus(firstResponder) {
            if let tv = firstResponder as? NSTextView {
                tv.selectAll(nil)
                return true
            }
            return false
        }
        guard !hasModalOverlay else { return false }
        resignTextFocus()
        selectAllPhotos()
        return !selectedPhotoIDs.isEmpty
    }

    @discardableResult
    func handleCopyShortcut() -> Bool {
        handleCopyShortcut(firstResponder: NSApp?.keyWindow?.firstResponder)
    }

    @discardableResult
    func handleCopyShortcut(firstResponder: NSResponder?) -> Bool {
        if let tv = firstResponder as? NSTextView,
           (tv.isEditable || tv.isSelectable),
           !tv.isHiddenOrHasHiddenAncestor,
           tv.selectedRange().length > 0 {
            tv.copy(nil)
            return true
        }
        guard !hasModalOverlay else { return false }
        guard activePhotoID != nil || !selectedPhotoIDs.isEmpty else { return false }
        copyAdjustments()
        return true
    }

    @discardableResult
    func handlePasteShortcut() -> Bool {
        handlePasteShortcut(firstResponder: NSApp?.keyWindow?.firstResponder)
    }

    @discardableResult
    func handlePasteShortcut(firstResponder: NSResponder?) -> Bool {
        if let tv = firstResponder as? NSTextView,
           tv.isEditable,
           !tv.isHiddenOrHasHiddenAncestor {
            tv.paste(nil)
            return true
        }
        guard !hasModalOverlay, clipboardParams != nil else { return false }
        resignTextFocus()
        pasteAdjustments(toSelectedInCatalog: true)
        return true
    }

    @discardableResult
    func handleEscapeKey() -> Bool {
        guard !hasModalOverlay else { return false }
        if isPickingWB { isPickingWB = false; return true }
        if isCropToolExpanded { isCropToolExpanded = false; return true }
        if isPlacingVignetteCenter { isPlacingVignetteCenter = false; return true }
        if isPlacingSunCenter { isPlacingSunCenter = false; return true }
        if isDodgeBurnActive { isDodgeBurnActive = false; return true }
        if isPaintingMask { isPaintingMask = false; return true }
        if isPickingLensFocus { isPickingLensFocus = false; return true }
        if isErasingObjects { isErasingObjects = false; return true }
        if isPickingPointColor { isPickingPointColor = false; return true }
        if mode != .catalog {
            if !viewport.isFit {
                viewport.resetZoom()
                return true
            }
            if isCompareMode {
                isCompareMode = false
                return true
            }
            mode = .catalog
            return true
        }
        if selectedPhotoIDs.count > 1 {
            deselectAllPhotos()
            return true
        }
        return false
    }

    private enum KeyCode {
        static let a: UInt16 = 0x00
        static let s: UInt16 = 0x01
        static let d: UInt16 = 0x02
        static let f: UInt16 = 0x03
        static let z: UInt16 = 0x06
        static let x: UInt16 = 0x07
        static let c: UInt16 = 0x08
        static let v: UInt16 = 0x09
        static let w: UInt16 = 0x0D
        static let e: UInt16 = 0x0E
        static let r: UInt16 = 0x0F
        static let n1: UInt16 = 0x12
        static let n2: UInt16 = 0x13
        static let n3: UInt16 = 0x14
        static let n4: UInt16 = 0x15
        static let n5: UInt16 = 0x17
        static let equal: UInt16 = 0x18
        static let minus: UInt16 = 0x1B
        static let n0: UInt16 = 0x1D
        static let rightBracket: UInt16 = 0x1E
        static let u: UInt16 = 0x20
        static let leftBracket: UInt16 = 0x21
        static let i: UInt16 = 0x22
        static let p: UInt16 = 0x23
        static let returnKey: UInt16 = 0x24
        static let j: UInt16 = 0x26
        static let backslash: UInt16 = 0x2A
        static let comma: UInt16 = 0x2B
        static let m: UInt16 = 0x2E
        static let escape: UInt16 = 0x35
        static let keypadPlus: UInt16 = 0x45
        static let keypadEnter: UInt16 = 0x4C
        static let keypadMinus: UInt16 = 0x4E
        static let keypad0: UInt16 = 0x52
        static let keypad1: UInt16 = 0x53
        static let keypad2: UInt16 = 0x54
        static let keypad3: UInt16 = 0x55
        static let keypad4: UInt16 = 0x56
        static let keypad5: UInt16 = 0x57
        static let leftArrow: UInt16 = 0x7B
        static let rightArrow: UInt16 = 0x7C
        static let downArrow: UInt16 = 0x7D
        static let upArrow: UInt16 = 0x7E
    }

    @discardableResult
    func handleKeyShortcut(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        characters: String? = nil
    ) -> Bool {
        handleKeyShortcut(
            keyCode: keyCode,
            modifiers: modifiers,
            characters: characters,
            firstResponder: NSApp?.keyWindow?.firstResponder
        )
    }

    @discardableResult
    func handleKeyShortcut(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        characters: String? = nil,
        firstResponder: NSResponder?
    ) -> Bool {
        let mods = modifiers.intersection([.command, .shift, .option, .control])
        guard !mods.contains(.control), !hasModalOverlay else { return false }

        let chars = characters?.lowercased()
        let isTextEditing = Self.isVisibleEditableTextResponder(firstResponder)
        let hasTargetPhoto = activePhotoID != nil || !selectedPhotoIDs.isEmpty

        if mods.isEmpty {
            if keyCode == KeyCode.escape {
                if isTextEditing {
                    resignTextFocus()
                    return true
                }
                return handleEscapeKey()
            }
            guard !isTextEditing else { return false }
            switch keyCode {
            case KeyCode.returnKey, KeyCode.keypadEnter:
                if mode == .catalog, let photo = activePhoto {
                    selectPhoto(photo, openIn: .edit)
                    return true
                }
                return false
            case KeyCode.p:
                guard hasTargetPhoto else { return false }
                setFlag(1)
                return true
            case KeyCode.x:
                guard hasTargetPhoto else { return false }
                setFlag(-1)
                return true
            case KeyCode.u:
                guard hasTargetPhoto else { return false }
                setFlag(0)
                return true
            case KeyCode.f:
                guard hasTargetPhoto else { return false }
                toggleFavorite()
                return true
            case KeyCode.c:
                guard activePhoto != nil || isCompareMode else { return false }
                toggleCompareMode()
                return true
            case KeyCode.j:
                showClippingOverlay.toggle()
                return true
            case KeyCode.backslash:
                showBeforeAfterSplit.toggle()
                return true
            case KeyCode.n0, KeyCode.keypad0:
                guard hasTargetPhoto else { return false }
                setRating(0)
                return true
            case KeyCode.n1, KeyCode.keypad1:
                guard hasTargetPhoto else { return false }
                setRating(1)
                return true
            case KeyCode.n2, KeyCode.keypad2:
                guard hasTargetPhoto else { return false }
                setRating(2)
                return true
            case KeyCode.n3, KeyCode.keypad3:
                guard hasTargetPhoto else { return false }
                setRating(3)
                return true
            case KeyCode.n4, KeyCode.keypad4:
                guard hasTargetPhoto else { return false }
                setRating(4)
                return true
            case KeyCode.n5, KeyCode.keypad5:
                guard hasTargetPhoto else { return false }
                setRating(5)
                return true
            case KeyCode.leftArrow:
                navigatePhoto(delta: -1)
                return true
            case KeyCode.rightArrow:
                navigatePhoto(delta: 1)
                return true
            case KeyCode.upArrow:
                guard mode != .catalog, activePhoto != nil, !presets.isEmpty else { return false }
                navigatePreset(delta: -1)
                return true
            case KeyCode.downArrow:
                guard mode != .catalog, activePhoto != nil, !presets.isEmpty else { return false }
                navigatePreset(delta: 1)
                return true
            case KeyCode.leftBracket, KeyCode.rightBracket:
                guard mode == .edit && (isErasingObjects || isPaintingMask || isDodgeBurnActive) else { return false }
                let delta: Double = (keyCode == KeyCode.rightBracket) ? 1 : -1
                if isErasingObjects {
                    eraseBrushSize = min(140, max(8, eraseBrushSize + delta * 8))
                } else if isPaintingMask {
                    maskBrushSize = min(140, max(8, maskBrushSize + delta * 8))
                } else if isDodgeBurnActive {
                    dodgeBurnBrushSize = min(100, max(5, dodgeBurnBrushSize + delta * 6))
                }
                return true
            default:
                return false
            }
        }

        if mods == .shift {
            guard !isTextEditing else { return false }
            if keyCode == KeyCode.a {
                autoAdvanceCulling.toggle()
                return true
            }
            return false
        }

        if mods == .option {
            guard !isTextEditing else { return false }
            switch keyCode {
            case KeyCode.w:
                guard activePhoto != nil else { return false }
                ensureActivePhotoLoaded()
                mode = .edit
                isPickingWB.toggle()
                return true
            case KeyCode.f:
                showFocusMask.toggle()
                return true
            default:
                return false
            }
        }

        if mods == .command {
            if keyCode == KeyCode.a || chars == "a" {
                guard !Self.hasNonEmptyEditableTextFocus(firstResponder) else { return false }
                shortcutHints.handleKeyDown()
                resignTextFocus()
                selectAllPhotos()
                return true
            }
            if keyCode == KeyCode.d || chars == "d" {
                guard !isTextEditing, !selectedPhotoIDs.isEmpty else { return false }
                shortcutHints.handleKeyDown()
                resignTextFocus()
                deselectAllPhotos()
                return true
            }
            switch keyCode {
            case KeyCode.c:
                if let tv = firstResponder as? NSTextView,
                   (tv.isEditable || tv.isSelectable),
                   !tv.isHiddenOrHasHiddenAncestor,
                   tv.selectedRange().length > 0 {
                    return false
                }
                guard hasTargetPhoto else { return false }
                shortcutHints.handleKeyDown()
                copyAdjustments()
                return true
            case KeyCode.v:
                guard !isTextEditing, clipboardParams != nil else { return false }
                shortcutHints.handleKeyDown()
                resignTextFocus()
                pasteAdjustments(toSelectedInCatalog: true)
                return true
            case KeyCode.z:
                guard !isTextEditing else { return false }
                shortcutHints.handleKeyDown()
                if canUndo { undo() }
                return true
            case KeyCode.e:
                guard activePhoto != nil else { return false }
                shortcutHints.hideImmediately()
                resignTextFocus()
                showExportSheet = true
                return true
            case KeyCode.i:
                shortcutHints.hideImmediately()
                resignTextFocus()
                openImportPhotosDialog()
                return true
            case KeyCode.f:
                shortcutHints.handleKeyDown()
                mode = .catalog
                showFilterPopover = true
                return true
            case KeyCode.comma:
                shortcutHints.handleKeyDown()
                showSettingsPopover.toggle()
                return true
            case KeyCode.n1, KeyCode.keypad1:
                shortcutHints.handleKeyDown()
                resignTextFocus()
                mode = .catalog
                return true
            case KeyCode.n2, KeyCode.keypad2:
                shortcutHints.handleKeyDown()
                resignTextFocus()
                ensureActivePhotoLoaded()
                mode = .edit
                return true
            case KeyCode.n0, KeyCode.keypad0:
                shortcutHints.handleKeyDown()
                resetZoom()
                return true
            case KeyCode.equal, KeyCode.keypadPlus:
                shortcutHints.handleKeyDown()
                setZoom(zoomScale * 1.25)
                return true
            case KeyCode.minus, KeyCode.keypadMinus:
                shortcutHints.handleKeyDown()
                setZoom(zoomScale / 1.25)
                return true
            // Fallbacks when user presses a displayed bare-key badge while still holding Command
            case KeyCode.x:
                if let tv = firstResponder as? NSTextView,
                   tv.isEditable,
                   !tv.isHiddenOrHasHiddenAncestor,
                   tv.selectedRange().length > 0 {
                    return false
                }
                guard !isTextEditing, hasTargetPhoto else { return false }
                shortcutHints.handleKeyDown()
                setFlag(-1)
                return true
            case KeyCode.p:
                guard !isTextEditing, hasTargetPhoto else { return false }
                shortcutHints.handleKeyDown()
                setFlag(1)
                return true
            case KeyCode.u:
                guard !isTextEditing, hasTargetPhoto else { return false }
                shortcutHints.handleKeyDown()
                setFlag(0)
                return true
            case KeyCode.j:
                guard !isTextEditing else { return false }
                shortcutHints.handleKeyDown()
                showClippingOverlay.toggle()
                return true
            case KeyCode.backslash:
                guard !isTextEditing else { return false }
                shortcutHints.handleKeyDown()
                showBeforeAfterSplit.toggle()
                return true
            case KeyCode.returnKey, KeyCode.keypadEnter:
                guard !isTextEditing, mode == .catalog, let photo = activePhoto else { return false }
                shortcutHints.handleKeyDown()
                selectPhoto(photo, openIn: .edit)
                return true
            case KeyCode.leftArrow:
                guard !isTextEditing else { return false }
                shortcutHints.handleKeyDown()
                navigatePhoto(delta: -1)
                return true
            case KeyCode.rightArrow:
                guard !isTextEditing else { return false }
                shortcutHints.handleKeyDown()
                navigatePhoto(delta: 1)
                return true
            case KeyCode.upArrow:
                guard !isTextEditing, mode != .catalog, activePhoto != nil, !presets.isEmpty else { return false }
                shortcutHints.handleKeyDown()
                navigatePreset(delta: -1)
                return true
            case KeyCode.downArrow:
                guard !isTextEditing, mode != .catalog, activePhoto != nil, !presets.isEmpty else { return false }
                shortcutHints.handleKeyDown()
                navigatePreset(delta: 1)
                return true
            case KeyCode.n3, KeyCode.keypad3:
                guard !isTextEditing, hasTargetPhoto else { return false }
                shortcutHints.handleKeyDown()
                setRating(3)
                return true
            case KeyCode.n4, KeyCode.keypad4:
                guard !isTextEditing, hasTargetPhoto else { return false }
                shortcutHints.handleKeyDown()
                setRating(4)
                return true
            case KeyCode.n5, KeyCode.keypad5:
                guard !isTextEditing, hasTargetPhoto else { return false }
                shortcutHints.handleKeyDown()
                setRating(5)
                return true
            default:
                return false
            }
        }

        if mods == [.command, .shift] {
            switch keyCode {
            case KeyCode.z:
                guard !isTextEditing else { return false }
                shortcutHints.handleKeyDown()
                if canRedo { redo() }
                return true
            case KeyCode.i:
                shortcutHints.hideImmediately()
                resignTextFocus()
                openImportFolderDialog()
                return true
            case KeyCode.a:
                guard activePhoto != nil, aiAvailable else { return false }
                shortcutHints.handleKeyDown()
                applyAIAuto()
                return true
            case KeyCode.s:
                guard activePhoto != nil else { return false }
                shortcutHints.handleKeyDown()
                createSnapshot()
                return true
            case KeyCode.c:
                guard activePhoto != nil else { return false }
                shortcutHints.handleKeyDown()
                copyAdjustments()
                return true
            case KeyCode.v:
                guard clipboardParams != nil else { return false }
                shortcutHints.handleKeyDown()
                resignTextFocus()
                pasteAdjustments(toSelectedInCatalog: true)
                return true
            case KeyCode.r:
                guard activePhoto != nil else { return false }
                shortcutHints.handleKeyDown()
                resetAllEdits()
                return true
            case KeyCode.m:
                guard counts.all > 0 else { return false }
                shortcutHints.hideImmediately()
                resignTextFocus()
                showAIMagicSheet = true
                return true
            case KeyCode.f:
                shortcutHints.handleKeyDown()
                withAnimation(.easeInOut(duration: 0.16)) {
                    showFilmstrip.toggle()
                }
                return true
            case KeyCode.equal:
                shortcutHints.handleKeyDown()
                setZoom(zoomScale * 1.25)
                return true
            default:
                return false
            }
        }

        if mods == [.command, .option] {
            switch keyCode {
            case KeyCode.s:
                shortcutHints.handleKeyDown()
                withAnimation(.easeInOut(duration: 0.16)) {
                    showSidebar.toggle()
                }
                return true
            case KeyCode.i:
                shortcutHints.handleKeyDown()
                withAnimation(.easeInOut(duration: 0.16)) {
                    showInspector.toggle()
                }
                return true
            case KeyCode.m:
                guard activePhoto != nil else { return false }
                shortcutHints.handleKeyDown()
                matchExposureAcrossBatch()
                return true
            case KeyCode.c:
                guard activePhoto != nil else { return false }
                shortcutHints.handleKeyDown()
                copyImageToClipboard()
                return true
            default:
                return false
            }
        }

        if mods == [.command, .shift, .option] {
            if keyCode == KeyCode.s {
                guard activePhoto != nil else { return false }
                shortcutHints.hideImmediately()
                resignTextFocus()
                openSyncSheet()
                return true
            }
            return false
        }

        return false
    }

    private func startSelectionShortcutMonitoring() {
        guard selectionKeyMonitor == nil else { return }
        selectionKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            let type = event.type
            let keyCode = event.keyCode
            let modifiers = event.modifierFlags
            let chars = event.charactersIgnoringModifiers
            let isRepeat = event.isARepeat
            let consumed = MainActor.assumeIsolated { () -> Bool in
                guard let self else { return false }
                let mods = modifiers.intersection([.command, .shift, .option, .control])
                if type == .keyUp {
                    if let activeKC = self.speedEditKeyCode, keyCode == activeKC {
                        let changed = self.speedEditDidChange
                        self.speedEditKeyCode = nil
                        self.speedEditDidChange = false
                        self.activeSpeedEdit = nil
                        if changed {
                            self.commitUndoSnapshot()
                            self.scheduleRender(interactive: false)
                        }
                    }
                    return false
                }
                if mods.isEmpty && self.mode == .edit && !self.hasModalOverlay
                    && !Self.isVisibleEditableTextResponder(NSApp?.keyWindow?.firstResponder),
                   let se = SpeedEditParam.from(keyCode: keyCode) {
                    if !isRepeat {
                        self.speedEditKeyCode = keyCode
                        self.speedEditDidChange = false
                        self.activeSpeedEdit = se
                    }
                    return true
                }
                return self.handleKeyShortcut(
                    keyCode: keyCode,
                    modifiers: modifiers,
                    characters: chars,
                    firstResponder: NSApp?.keyWindow?.firstResponder
                )
            }
            return consumed ? nil : event
        }
    }

    func selectAllPhotos() {
        resignTextFocus()
        let list = (mode == .catalog ? photos : (filmstripPhotos.isEmpty ? photos : filmstripPhotos))
        guard !list.isEmpty else { return }
        selectedPhotoIDs = Set(list.map(\.id))
        selectionAnchorID = list.first?.id
        if let aid = activePhotoID, !selectedPhotoIDs.contains(aid), let first = list.first {
            flushSave()
            activePhotoID = first.id
            loadActivePhoto(first)
        } else if activePhotoID == nil, let first = list.first {
            activePhotoID = first.id
            loadActivePhoto(first)
        }
        flashStatus("Selected \(list.count) photo\(list.count == 1 ? "" : "s")")
    }

    func deselectAllPhotos() {
        selectedPhotoIDs.removeAll()
        selectionAnchorID = nil
    }

    func invertSelection() {
        let list = (mode == .catalog ? photos : filmstripPhotos)
        guard !list.isEmpty else { return }
        selectedPhotoIDs = Set(list.map(\.id)).subtracting(selectedPhotoIDs)
        selectionAnchorID = list.first(where: { selectedPhotoIDs.contains($0.id) })?.id
    }

    func navigatePhoto(delta: Int) {
        if isCompareMode {
            stepCompareCandidate(delta: delta)
            return
        }
        let list = filmstripPhotos.isEmpty ? photos : filmstripPhotos
        guard !list.isEmpty else { return }
        if let aid = activePhotoID, let idx = list.firstIndex(where: { $0.id == aid }) {
            let next = min(max(idx + delta, 0), list.count - 1)
            if next != idx {
                selectPhoto(list[next])
            }
        } else if let aid = activePhotoID, let idx = photos.firstIndex(where: { $0.id == aid }) {
            let next = min(max(idx + delta, 0), photos.count - 1)
            if next != idx {
                selectPhoto(photos[next])
            }
        } else if let first = list.first {
            selectPhoto(first)
        }
    }

    var orderedPresetsForCycling: [PresetItem] {
        let base = ["Essentials", "Landscape", "Cinematic", "Film", "Monochrome", "Portrait", "Custom"]
        let present = Set(presets.map(\.category))
        var cats = base.filter { present.contains($0) }
        cats.append(contentsOf: present.subtracting(base).sorted())
        var result: [PresetItem] = []
        result.reserveCapacity(presets.count)
        for cat in cats {
            result.append(contentsOf: presets.filter { $0.category == cat })
        }
        return result
    }

    func navigatePreset(delta: Int) {
        guard activePhoto != nil else { return }
        let list = orderedPresetsForCycling
        guard !list.isEmpty else { return }
        PCHaptics.level()

        let currentSlot: Int
        if activePresetID != 0, let idx = list.firstIndex(where: { $0.id == activePresetID }) {
            currentSlot = idx + 1
        } else {
            currentSlot = 0
        }

        let totalSlots = list.count + 1
        let nextSlot = ((currentSlot + delta) % totalSlots + totalSlots) % totalSlots

        if nextSlot == 0 {
            userModifiedDuringLoad = true
            activePresetID = 0
            activeAIStyleID = nil
            activeAIFiveK = false
            activePresetBase = nil
            presetAmount = 1.0
            editParams = neutralPreservingGeometry()
            armFilterWash(direction: delta >= 0 ? 1.0 : -1.0)
            scheduleRender(interactive: false)
            commitUndoSnapshot()
            flashTriageToast(icon: "photo", text: "Original", colorName: "warm")
        } else {
            let preset = list[nextSlot - 1]
            applyPreset(preset, amount: 1.0, washDirection: delta >= 0 ? 1.0 : -1.0)
            flashTriageToast(icon: "sparkles", text: "\(preset.name)  \(nextSlot)/\(list.count)", colorName: "warm")
        }
    }

    // MARK: - Neighbor Preview LRU Cache & Prefetch

    private func storeCachedPreview(_ item: CachedPreview, for id: Int64) {
        previewCache[id] = item
        previewCacheOrder.removeAll { $0 == id }
        previewCacheOrder.append(id)
        while previewCacheOrder.count > maxPreviewCache {
            let evicted = previewCacheOrder.removeFirst()
            if evicted != activePhotoID && evicted != compareCandidateID {
                previewCache.removeValue(forKey: evicted)
            }
        }
    }

    private func scheduleNeighborPrefetch(around photoID: Int64) {
        prefetchTask?.cancel()
        let list = filmstripPhotos.isEmpty ? photos : filmstripPhotos
        guard let idx = list.firstIndex(where: { $0.id == photoID }) else { return }
        let candidateIndices = [idx + 1, idx + 2, idx - 1].filter { $0 >= 0 && $0 < list.count }
        let targets = candidateIndices.map { (list[$0].id, list[$0].path) }.filter { previewCache[$0.0] == nil }
        guard !targets.isEmpty else { return }

        prefetchTask = Task { [weak self] in
            for (tid, tpath) in targets {
                if Task.isCancelled { return }
                let loaded: CachedPreview? = await Task.detached(priority: .utility) {
                    guard let fast = ManagedImage.loadFastPreview(path: tpath, maxDim: 1400) else { return nil }
                    let inter = fast.resized(maxDim: 860) ?? fast
                    let thumb = fast.resized(maxDim: 210) ?? inter
                    let orig = fast.toCGImage()
                    let scene = fast.analyzeScene()
                    let palette = fast.extractPalette(count: 5)
                    return CachedPreview(fast: fast, interactive: inter, preset: thumb, originalCG: orig, scene: scene, palette: palette)
                }.value
                guard !Task.isCancelled, let loaded else { return }
                self?.storeCachedPreview(loaded, for: tid)
            }
        }
    }

    // MARK: - Triage Toast & Compare Mode

    func flashTriageToast(icon: String, text: String, colorName: String) {
        triageToastWork?.cancel()
        let toast = TriageToast(icon: icon, text: text, colorName: colorName)
        withAnimation(.spring(response: 0.18, dampingFraction: 0.85)) {
            triageToast = toast
        }
        let work = DispatchWorkItem { [weak self] in
            withAnimation(.easeOut(duration: 0.22)) {
                if self?.triageToast?.id == toast.id {
                    self?.triageToast = nil
                }
            }
        }
        triageToastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.72, execute: work)
    }

    func toggleCompareMode() {
        if isCompareMode {
            isCompareMode = false
            compareCandidateImage = nil
            return
        }
        ensureActivePhotoLoaded()
        if mode == .catalog {
            mode = .edit
        }
        let list = filmstripPhotos.isEmpty ? photos : filmstripPhotos
        if compareCandidateID == nil || compareCandidateID == activePhotoID {
            if let aid = activePhotoID, let idx = list.firstIndex(where: { $0.id == aid }) {
                if idx + 1 < list.count {
                    compareCandidateID = list[idx + 1].id
                } else if idx > 0 {
                    compareCandidateID = list[idx - 1].id
                }
            } else {
                compareCandidateID = list.first(where: { $0.id != activePhotoID })?.id
            }
        }
        resetZoom()
        isCompareMode = true
        if let cand = compareCandidatePhoto {
            loadCompareCandidate(cand)
        }
    }

    func stepCompareCandidate(delta: Int) {
        let list = filmstripPhotos.isEmpty ? photos : filmstripPhotos
        guard list.count > 1 else { return }
        let startIdx = compareCandidateID.flatMap { id in list.firstIndex(where: { $0.id == id }) }
            ?? activePhotoID.flatMap { id in list.firstIndex(where: { $0.id == id }) }
            ?? 0
        var idx = startIdx + delta
        if idx >= 0 && idx < list.count && list[idx].id == activePhotoID {
            idx += delta
        }
        guard idx >= 0 && idx < list.count else { return }
        compareCandidateID = list[idx].id
        loadCompareCandidate(list[idx])
    }

    func swapComparePhotos() {
        guard isCompareMode, let leftID = activePhotoID, let rightID = compareCandidateID, leftID != rightID,
              let newActive = photos.first(where: { $0.id == rightID }),
              let newCand = photos.first(where: { $0.id == leftID }) else { return }
        flushSave()
        activePhotoID = newActive.id
        compareCandidateID = newCand.id
        loadActivePhoto(newActive)
        loadCompareCandidate(newCand)
    }

    private func loadCompareCandidate(_ photo: PhotoItem) {
        compareGeneration += 1
        let gen = compareGeneration
        let pid = photo.id
        let path = photo.path
        let clipping = showClippingOverlay
        let fmask = showFocusMask
        let cached = previewCache[pid]
        compareCandidateLoading = (cached == nil)

        Task { [weak self] in
            guard let self else { return }
            let (params, _, _) = await self.catalog.loadEdits(photoID: pid)
            guard self.compareGeneration == gen, self.compareCandidateID == pid else { return }
            let preview: CachedPreview?
            if let c = cached {
                preview = c
            } else {
                let loaded = await Task.detached(priority: .userInitiated) { () -> CachedPreview? in
                    guard let fast = ManagedImage.loadFastPreview(path: path, maxDim: 1400) else { return nil }
                    let inter = fast.resized(maxDim: 860) ?? fast
                    let thumb = fast.resized(maxDim: 210) ?? inter
                    let orig = fast.toCGImage()
                    let scene = fast.analyzeScene()
                    let palette = fast.extractPalette(count: 5)
                    return CachedPreview(fast: fast, interactive: inter, preset: thumb, originalCG: orig, scene: scene, palette: palette)
                }.value
                if let loaded { self.storeCachedPreview(loaded, for: pid) }
                preview = loaded
            }
            guard self.compareGeneration == gen, self.compareCandidateID == pid, let pv = preview else {
                self.compareCandidateLoading = false
                return
            }
            let cg = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                let processed = pv.fast.process(params: params, applyCrop: true)
                return processed?.toCGImage(showClipping: clipping, showFocusMask: fmask)
            }.value
            guard self.compareGeneration == gen, self.compareCandidateID == pid else { return }
            self.compareCandidateLoading = false
            self.compareCandidateImage = cg ?? pv.originalCG
        }
    }

    func refreshCompareCandidateRender() {
        guard isCompareMode, let cand = compareCandidatePhoto else { return }
        loadCompareCandidate(cand)
    }

    // MARK: - Importing

    func openImportPhotosDialog() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Import"
        panel.message = "Select photos, RAW files, or folders to add to your catalog"
        if panel.runModal() == .OK {
            enqueueImport(urls: panel.urls)
        }
    }

    func openImportFolderDialog() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Import Folder"
        panel.message = "Choose folder(s) to recursively import photos into PhotoCat"
        if panel.runModal() == .OK {
            enqueueImport(urls: panel.urls)
        }
    }

    func cancelImport() {
        importTask?.cancel()
        importTask = nil
        pendingImports.removeAll()
        isImporting = false
        flashStatus("Import cancelled")
    }

    func importFilePaths(_ paths: [String]) {
        enqueueImport(urls: paths.map { URL(fileURLWithPath: $0) })
    }

    func importFolderPath(_ path: String) {
        enqueueImport(urls: [URL(fileURLWithPath: path)])
    }

    nonisolated private static func expandImportURLs(_ urls: [URL]) -> [String] {
        var result: [String] = []
        let fm = FileManager.default
        for url in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                if let en = fm.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                ) {
                    for case let fileURL as URL in en {
                        let isReg = (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
                        if isReg && CatalogBridge.isSupportedPhotoPath(fileURL.path) {
                            result.append(fileURL.path)
                        }
                    }
                }
            } else if CatalogBridge.isSupportedPhotoPath(url.path) {
                result.append(url.path)
            }
        }
        return result
    }

    func enqueueImport(urls: [URL]) {
        guard !urls.isEmpty else { return }
        pendingImports.append(urls)
        // A running import picks this up when it is done with its current files
        guard !isImporting else { return }
        isImporting = true
        importProcessed = 0
        importTotal = 0
        importCurrentFile = "Scanning files..."

        importTask = Task { [weak self] in
            var found = 0
            var imported = 0
            while let self, !Task.isCancelled, !self.pendingImports.isEmpty {
                let (f, i) = await self.runImport(urls: self.pendingImports.removeFirst())
                found += f
                imported += i
            }
            guard let self, !Task.isCancelled else { return }
            self.isImporting = false
            self.importCurrentFile = ""
            self.flashStatus(found == 0 ? "No supported image or RAW files found" : "Imported \(imported) photo(s)")
        }
    }

    private func runImport(urls: [URL]) async -> (found: Int, imported: Int) {
        let thumbDir = catalog.thumbDirURL.path
        let catalogRef = catalog
        let expandedPaths: [String] = await Task.detached(priority: .userInitiated) {
            Self.expandImportURLs(urls)
        }.value

        guard !Task.isCancelled, !expandedPaths.isEmpty else { return (0, 0) }

        let alreadyProcessed = self.importProcessed
        self.importTotal = alreadyProcessed + expandedPaths.count

        let maxConcurrent = 4
        var nextIdx = 0
        var importedCount = 0
        var processedCount = 0
        var nextRefresh = Date.distantPast
        var refreshedSinceLast = 0

        await withTaskGroup(of: (String, (pc_exif_t, String)?).self) { group in
            func addNext() {
                guard nextIdx < expandedPaths.count, !Task.isCancelled else { return }
                let path = expandedPaths[nextIdx]
                nextIdx += 1
                group.addTask(priority: .userInitiated) {
                    let prepared = CatalogBridge.prepareImport(path: path, thumbDir: thumbDir)
                    return (path, prepared)
                }
            }

            for _ in 0..<min(maxConcurrent, expandedPaths.count) {
                addNext()
            }

            for await (path, prepared) in group {
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                processedCount += 1
                let name = (path as NSString).lastPathComponent
                if let (exif, thumbPath) = prepared {
                    if let id = await catalogRef.upsertPrepared(path: path, exif: exif, thumbPath: thumbPath) {
                        importedCount += 1
                        self.previewCache.removeValue(forKey: id)
                        self.previewCacheOrder.removeAll { $0 == id }
                        refreshedSinceLast += 1
                    }
                }

                self.importProcessed = alreadyProcessed + processedCount
                self.importCurrentFile = name

                let now = Date()
                // Show the first photos at once, then spend at most ~10% of the time on reloading the grid
                if refreshedSinceLast > 0 && now >= nextRefresh {
                    refreshedSinceLast = 0
                    await self.refreshCatalog()
                    let cost = Date().timeIntervalSince(now)
                    nextRefresh = Date().addingTimeInterval(max(0.8, cost * 10))
                    if let first = self.photos.first, self.workingProxy == nil {
                        self.selectPhoto(first)
                    }
                }

                addNext()
            }
        }

        await self.refreshCatalog()
        if let first = self.photos.first, self.workingProxy == nil {
            self.selectPhoto(first)
        }
        return (expandedPaths.count, importedCount)
    }

    func loadDemoPhotos() {
        flashStatus("Generating demo photos...")
        let demoDir = catalog.dbURL.deletingLastPathComponent().appendingPathComponent("demo_samples", isDirectory: true)
        Task.detached { [weak self] in
            let urls = DemoPhotoGenerator.generateDemoSamples(in: demoDir)
            await MainActor.run { [weak self] in
                self?.enqueueImport(urls: urls)
            }
        }
    }

    func handleDrop(providers: [NSItemProvider]) -> Bool {
        var urls: [URL] = []
        let group = DispatchGroup()
        let lock = NSLock()
        var found = false
        for prov in providers where prov.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            found = true
            group.enter()
            prov.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                guard let data = item as? Data,
                      let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                lock.lock()
                urls.append(url)
                lock.unlock()
            }
        }
        if found {
            group.notify(queue: .main) { [weak self] in
                self?.enqueueImport(urls: urls)
            }
        }
        return found
    }

    // MARK: - Loading Active Photo & Dual-Res Rendering Pipeline

    private func loadActivePhoto(_ photo: PhotoItem) {
        let photoID = photo.id
        let path = photo.path
        let isCatalogBrowse = (self.mode == .catalog)
        let now = CACurrentMediaTime()
        let isRapidSwitch = (now - lastPhotoSwitchTime) < 0.14
        lastPhotoSwitchTime = now
        deferredSecondaryWorkTask?.cancel()
        deferredSecondaryWorkTask = nil

        activeLoadTask?.cancel()
        rawUpgradeTask?.cancel()
        rawUpgradeTask = nil
        portraitAnalysisTask?.cancel()
        portraitAnalysisTask = nil
        if hoveredPortraitSuggestion != nil { hoveredPortraitSuggestion = nil }
        if let cachedReport = portraitReportCache[photoID] {
            portraitReport = cachedReport
        } else if portraitReport != nil {
            portraitReport = nil
        }
        fullRawLoadedPhotoID = nil
        rsfnetPreviewTask?.cancel()
        presetPreviewTask?.cancel()
        isLoadingPhoto = true
        workingProxy = nil
        interactiveProxy = nil
        presetProxy = nil
        proxyPhotoID = nil
        switchEditHistory(to: photoID)
        if !thumbStore.presetPreviews.isEmpty { thumbStore.presetPreviews.removeAll() }
        if !thumbStore.rsfnetPreviews.isEmpty { thumbStore.rsfnetPreviews.removeAll() }
        rsfnetFittedCache.removeAll()
        endHoverPreview()
        hoverPreviewCache.removeAll()
        preAIRetouchParams = nil
        vlmTask?.cancel()
        vlmTask = nil
        if isRunningVLM { isRunningVLM = false }
        if !vlmStatusText.isEmpty { vlmStatusText = "" }
        if vlmResult != nil { vlmResult = nil }
        rsfnetPreviewRequestedGen = -1
        if !aiStylePreviews.isEmpty { aiStylePreviews.removeAll() }
        if !aiStyleParams.isEmpty { aiStyleParams.removeAll() }
        if aiFiveKPreview != nil { aiFiveKPreview = nil }
        if aiFiveKCubePath != nil { aiFiveKCubePath = nil }
        if aiSceneSummary != nil { aiSceneSummary = nil }
        if !aiScenePills.isEmpty { aiScenePills = [] }
        if activeAIStyleID != nil { activeAIStyleID = nil }
        if activeAIFiveK { activeAIFiveK = false }
        if isPickingWB { isPickingWB = false }
        if !snapshots.isEmpty { snapshots.removeAll() }
        if !paletteSwatches.isEmpty { paletteSwatches.removeAll() }
        userModifiedDuringLoad = false
        previewGeneration += 1
        if zoomScale != 1.0 { zoomScale = 1.0 }
        if zoomOffset != .zero { zoomOffset = .zero }
        pendingFilterWash = nil
        if activeFilterWash != nil { activeFilterWash = nil }
        renderedProxyImage = nil
        zoomTiles.reset(forPhotoID: photoID, path: path, isRaw: photo.isRaw)

        activeLoadTask = Task {
            let (savedParams, savedPresetID, savedAmount) = await catalog.loadEdits(photoID: photoID)
            guard !Task.isCancelled, self.activePhotoID == photoID else { return }

            if !userModifiedDuringLoad {
                reconcileEditHistory(photoID: photoID, saved: savedParams)
                editParams = savedParams
                lastCommittedParams = savedParams
                lastPersisted = (photoID, savedParams)
                activePresetID = savedPresetID
                presetAmount = savedAmount
                activePresetBase = presets.first(where: { $0.id == savedPresetID })?.params
            }

            // 1. Instant preview (~0ms on LRU cache hit, ~20ms via embedded JPEG + DCT scale)
            let cachedPreview = previewCache[photoID]
            let fastLoaded: CachedPreview?
            if let cachedPreview {
                fastLoaded = cachedPreview
            } else {
                if isRapidSwitch {
                    if let thumbCG = ThumbnailCache.shared.cachedFilmstripCGImage(
                        editedPath: photo.editedThumbPath,
                        thumbPath: photo.thumbPath
                    ) {
                        originalImage = thumbCG
                        renderedImage = thumbCG
                    }
                    try? await Task.sleep(for: .milliseconds(90))
                    guard !Task.isCancelled, self.activePhotoID == photoID else { return }
                } else if isCatalogBrowse {
                    try? await Task.sleep(for: .milliseconds(50))
                    guard !Task.isCancelled, self.activePhotoID == photoID else { return }
                }
                let decoded = await Task.detached(priority: .userInitiated) { () -> CachedPreview? in
                    guard let fast = ManagedImage.loadFastPreview(path: path, maxDim: 1400) else {
                        return nil
                    }
                    let inter = fast.resized(maxDim: 860) ?? fast
                    let thumb = fast.resized(maxDim: 210) ?? inter
                    let orig = fast.toCGImage()
                    let scene = fast.analyzeScene()
                    let palette = fast.extractPalette(count: 5)
                    return CachedPreview(fast: fast, interactive: inter, preset: thumb, originalCG: orig, scene: scene, palette: palette)
                }.value
                if let decoded { storeCachedPreview(decoded, for: photoID) }
                fastLoaded = decoded
            }

            guard !Task.isCancelled, self.activePhotoID == photoID else { return }
            isLoadingPhoto = false

            if let pv = fastLoaded {
                workingProxy = pv.fast
                interactiveProxy = pv.interactive
                presetProxy = pv.preset
                proxyPhotoID = photoID
                originalImage = pv.originalCG
                sceneAnalysis = pv.scene
                paletteSwatches = pv.palette
                recomputeRecommendations()
                scheduleRender(interactive: false)
                if isRapidSwitch && cachedPreview != nil {
                    deferredSecondaryWorkTask = Task { [weak self] in
                        try? await Task.sleep(for: .milliseconds(120))
                        guard let self, !Task.isCancelled, self.activePhotoID == photoID else { return }
                        if self.mode != .catalog {
                            self.scheduleNeighborPrefetch(around: photoID)
                            self.schedulePortraitAnalysis(photoID: photoID, image: pv.fast, cg: pv.originalCG)
                        }
                        if self.mode == .edit {
                            self.generateRSFNetPreviewsIfNeeded()
                            self.generatePresetPreviewsIfNeeded()
                        }
                        let snaps = await self.catalog.fetchSnapshots(photoID: photoID)
                        if self.activePhotoID == photoID {
                            self.snapshots = snaps
                        }
                    }
                } else {
                    if self.mode != .catalog {
                        scheduleNeighborPrefetch(around: photoID)
                        schedulePortraitAnalysis(photoID: photoID, image: pv.fast, cg: pv.originalCG)
                    }
                    if mode == .edit {
                        generateRSFNetPreviewsIfNeeded()
                        generatePresetPreviewsIfNeeded()
                    }
                    Task { [weak self] in
                        guard let self else { return }
                        let snaps = await self.catalog.fetchSnapshots(photoID: photoID)
                        if self.activePhotoID == photoID {
                            self.snapshots = snaps
                        }
                    }
                }
            } else {
                workingProxy = nil
                interactiveProxy = nil
                presetProxy = nil
                originalImage = nil
                renderedImage = nil
                flashStatus("Failed to load \(photo.filename)")
                return
            }

            // 2. For RAW files in workspace modes, debounce 160ms and upgrade to 16-bit LibRaw
            scheduleRawUpgradeIfNeeded(for: photo)
        }
    }

    /// Long side of the RAW working image: about what the canvas can show between the side panels,
    /// so a Retina display gets real pixels instead of an enlarged 1800 px image.
    static func proxyMaxDim(for screen: NSScreen?) -> Int {
        guard let screen else { return 1800 }
        return proxyMaxDim(screenPixelWidth: screen.frame.width * screen.backingScaleFactor)
    }

    nonisolated static func proxyMaxDim(screenPixelWidth: CGFloat) -> Int {
        min(max(Int(screenPixelWidth * 0.8), 1800), 2880)
    }

    private func scheduleRawUpgradeIfNeeded(for photo: PhotoItem) {
        guard photo.isRaw, self.mode != .catalog, fullRawLoadedPhotoID != photo.id else { return }
        let photoID = photo.id
        let path = photo.path
        let gen = previewGeneration
        let maxDim = Self.proxyMaxDim(for: (NSApp as NSApplication?)?.mainWindow?.screen ?? NSScreen.main)
        rawUpgradeTask?.cancel()
        rawUpgradeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard let self, !Task.isCancelled, self.activePhotoID == photoID, self.previewGeneration == gen else { return }
            let hq: (ManagedImage, ManagedImage, ManagedImage, CGImage?)? =
                await Task.detached(priority: .utility) {
                    guard let full = ManagedImage.load(path: path, maxDim: Int32(maxDim), halfSizeRaw: true) else {
                        return nil
                    }
                    let inter = full.resized(maxDim: 860) ?? full
                    let preset = full.resized(maxDim: 256) ?? inter
                    let orig = full.toCGImage()
                    return (full, inter, preset, orig)
                }.value
            guard !Task.isCancelled, self.activePhotoID == photoID, self.previewGeneration == gen,
                  let (full, inter, preset, orig) = hq else {
                return
            }
            self.fullRawLoadedPhotoID = photoID
            self.workingProxy = full
            self.interactiveProxy = inter
            self.presetProxy = preset
            self.originalImage = orig
            self.rsfnetFittedCache.removeAll()
            self.hoverPreviewCache.removeAll()
            self.thumbStore.presetPreviews.removeAll()
            self.rsfnetPreviewRequestedGen = -1
            if self.mode == .edit {
                self.generateRSFNetPreviewsIfNeeded()
                self.generatePresetPreviewsIfNeeded()
            }
            // Re-render current edits on the true 16-bit RAW without resetting user edits
            self.scheduleRender(interactive: false)
        }
    }

    func ensureActivePhotoLoaded() {
        guard let photo = activePhoto else { return }
        if proxyPhotoID != photo.id {
            loadActivePhoto(photo)
        } else {
            if photo.isRaw && fullRawLoadedPhotoID != photo.id {
                scheduleRawUpgradeIfNeeded(for: photo)
            }
            if portraitReport == nil, let img = workingProxy, let cg = originalImage {
                schedulePortraitAnalysis(photoID: photo.id, image: img, cg: cg)
            }
        }
    }

    // MARK: - Portrait Retouch Advisor & Frequency-Separated Healing

    func schedulePortraitAnalysis(photoID: Int64, image: ManagedImage, cg: CGImage?) {
        guard let cg else { return }
        if let cached = portraitReportCache[photoID] {
            if portraitReport == nil {
                portraitReport = cached
            }
            return
        }
        portraitAnalysisTask?.cancel()
        portraitAnalysisTask = Task { [weak self] in
            let report: PortraitReport? = await Task.detached(priority: .utility) {
                PortraitAdvisor.analyze(cgImage: cg, managedImage: image)
            }.value
            guard let self, !Task.isCancelled, self.activePhotoID == photoID else { return }
            if let report {
                self.portraitReportCache[photoID] = report
                self.portraitReport = report
            } else {
                self.portraitReport = nil
            }
        }
    }

    private func spotsMatch(_ a: pc_heal_spot_t, _ b: pc_heal_spot_t) -> Bool {
        let dx = a.x - b.x
        let dy = a.y - b.y
        return (dx * dx + dy * dy) < 0.00012
    }

    func isBlemishSpotApplied(_ spot: pc_heal_spot_t) -> Bool {
        let count = max(0, min(Int(editParams.heal_spot_count), Int(PC_MAX_HEAL_SPOTS)))
        guard count > 0, (editParams.enabled_tools & UInt32(PC_TOOL_PORTRAIT)) != 0,
              editParams.portrait_blemish_amount > 0.01 else {
            return false
        }
        var tmp = editParams.heal_spots
        return withUnsafePointer(to: &tmp) { ptr in
            let buf = UnsafeRawPointer(ptr).assumingMemoryBound(to: pc_heal_spot_t.self)
            for i in 0..<count {
                if spotsMatch(buf[i], spot) && buf[i].strength > 0.01 {
                    return true
                }
            }
            return false
        }
    }

    func isPortraitSuggestionApplied(_ suggestion: PortraitSuggestion) -> Bool {
        guard (editParams.enabled_tools & UInt32(PC_TOOL_PORTRAIT)) != 0 else { return false }
        switch suggestion.kind {
        case .blemishes:
            return editParams.heal_spot_count > 0 && editParams.portrait_blemish_amount > 0.01
        case .eyes:
            return editParams.portrait_eye_enhance > 0.5
        case .undereye:
            return editParams.portrait_undereye > 0.5
        case .skin:
            return editParams.portrait_skin_smooth > 0.5
        case .faceLight:
            return editParams.portrait_face_light > 0.5
        }
    }

    func toggleBlemishSpot(_ spot: pc_heal_spot_t) {
        guard let report = framedPortraitReport else { return }
        PCHaptics.alignment()
        let removing = isBlemishSpotApplied(spot)
        armFilterWash(direction: removing ? -1.0 : 1.0)
        updateParams({ p in
            p.portrait_face = report.face
            p.enabled_tools |= UInt32(PC_TOOL_PORTRAIT)
            if p.portrait_blemish_amount <= 0.01 {
                p.portrait_blemish_amount = 100
            }
            let maxCount = Int(PC_MAX_HEAL_SPOTS)
            var count = max(0, min(Int(p.heal_spot_count), maxCount))
            withUnsafeMutablePointer(to: &p.heal_spots) { tuplePtr in
                let base = UnsafeMutableRawPointer(tuplePtr).assumingMemoryBound(to: pc_heal_spot_t.self)
                if removing {
                    var writeIdx = 0
                    for i in 0..<count {
                        if !self.spotsMatch(base[i], spot) {
                            base[writeIdx] = base[i]
                            writeIdx += 1
                        }
                    }
                    count = writeIdx
                } else if count < maxCount {
                    base[count] = spot
                    count += 1
                }
            }
            p.heal_spot_count = Int32(count)
        }, commit: true)
    }

    func togglePortraitSuggestion(_ suggestion: PortraitSuggestion) {
        guard let report = framedPortraitReport else { return }
        PCHaptics.alignment()
        let removing = isPortraitSuggestionApplied(suggestion)
        armFilterWash(direction: removing ? -1.0 : 1.0)
        updateParams({ p in
            p.portrait_face = report.face
            p.enabled_tools |= UInt32(PC_TOOL_PORTRAIT)
            switch suggestion.kind {
            case .blemishes:
                if removing {
                    p.heal_spot_count = 0
                } else {
                    p.portrait_blemish_amount = 100
                    let toWrite = min(report.blemishSpots.count, Int(PC_MAX_HEAL_SPOTS))
                    withUnsafeMutablePointer(to: &p.heal_spots) { tuplePtr in
                        let base = UnsafeMutableRawPointer(tuplePtr).assumingMemoryBound(to: pc_heal_spot_t.self)
                        for i in 0..<toWrite {
                            base[i] = report.blemishSpots[i]
                        }
                    }
                    p.heal_spot_count = Int32(toWrite)
                }
            case .eyes:
                p.portrait_eye_enhance = removing ? 0 : suggestion.suggestedAmount
            case .undereye:
                p.portrait_undereye = removing ? 0 : suggestion.suggestedAmount
            case .skin:
                p.portrait_skin_smooth = removing ? 0 : suggestion.suggestedAmount
            case .faceLight:
                p.portrait_face_light = removing ? 0 : suggestion.suggestedAmount
            }
        }, commit: true)
        if !removing {
            flashTriageToast(icon: suggestion.kind.icon, text: suggestion.title, colorName: "warm")
        }
    }

    func applyAllPortraitSuggestions() {
        guard let report = framedPortraitReport, !report.suggestions.isEmpty else { return }
        PCHaptics.alignment()
        armFilterWash(direction: 1.0)
        updateParams({ p in
            p.portrait_face = report.face
            p.enabled_tools |= UInt32(PC_TOOL_PORTRAIT)
            for s in report.suggestions {
                switch s.kind {
                case .blemishes:
                    p.portrait_blemish_amount = 100
                    let toWrite = min(report.blemishSpots.count, Int(PC_MAX_HEAL_SPOTS))
                    withUnsafeMutablePointer(to: &p.heal_spots) { tuplePtr in
                        let base = UnsafeMutableRawPointer(tuplePtr).assumingMemoryBound(to: pc_heal_spot_t.self)
                        for i in 0..<toWrite {
                            base[i] = report.blemishSpots[i]
                        }
                    }
                    p.heal_spot_count = Int32(toWrite)
                case .eyes:
                    p.portrait_eye_enhance = max(p.portrait_eye_enhance, s.suggestedAmount)
                case .undereye:
                    p.portrait_undereye = max(p.portrait_undereye, s.suggestedAmount)
                case .skin:
                    p.portrait_skin_smooth = max(p.portrait_skin_smooth, s.suggestedAmount)
                case .faceLight:
                    p.portrait_face_light = max(p.portrait_face_light, s.suggestedAmount)
                }
            }
        }, commit: true)
        flashTriageToast(icon: "sparkles", text: "Portrait Retouch Applied", colorName: "warm")
    }

    func resetPortraitSuggestions() {
        guard editParams.isToolModified(UInt32(PC_TOOL_PORTRAIT)) else { return }
        PCHaptics.alignment()
        armFilterWash(direction: -1.0)
        updateParams({ p in
            p.resetTool(UInt32(PC_TOOL_PORTRAIT))
        }, commit: true)
        flashTriageToast(icon: "arrow.counterclockwise", text: "Portrait Retouch Reverted", colorName: "warm")
    }

    func clearPortraitHealSpots() {
        guard editParams.heal_spot_count > 0 else { return }
        armFilterWash(direction: -1.0)
        updateParams({ p in
            p.heal_spot_count = 0
        }, commit: true)
    }

    // MARK: - Cursor-Anchored Zoom & Clamped Pan

    func clampPanOffset(_ offset: CGSize, scale: CGFloat, canvasSize: CGSize, fitSize: CGSize) -> CGSize {
        viewport.clampPanOffset(offset, scale: scale, canvasSize: canvasSize, fitSize: fitSize)
    }

    func setZoom(_ targetScale: CGFloat, anchor: CGPoint? = nil, canvasSize: CGSize = .zero, fitSize: CGSize = .zero, fromPinch: Bool = false) {
        viewport.setZoom(targetScale, anchor: anchor, canvasSize: canvasSize, fitSize: fitSize, fromPinch: fromPinch)
    }

    func panBy(dx: CGFloat, dy: CGFloat, canvasSize: CGSize, fitSize: CGSize) {
        viewport.panBy(dx: dx, dy: dy, canvasSize: canvasSize, fitSize: fitSize)
    }

    func resetZoom() {
        viewport.resetZoom()
    }

    func flashZoomHUD() {
        viewport.flashHUD()
    }

    // MARK: - White Balance Eyedropper, Snapshots, Palette & Clipboard

    func pickWhiteBalance(at nx: Float, ny: Float) {
        guard let src = workingProxy ?? interactiveProxy else { return }
        guard let wb = src.estimateWB(nx: nx, ny: ny) else { return }
        updateParams({ p in
            p.temperature = wb.temp
            p.tint = wb.tint
        }, commit: true)
        isPickingWB = false
        flashStatus(String(format: "WB set: Temp %+.0f, Tint %+.0f", wb.temp, wb.tint))
    }

    func applyAutoWhiteBalance() {
        guard let src = workingProxy ?? presetProxy else { return }
        guard let wb = src.estimateAutoWB() else { return }
        updateParams({ p in
            p.temperature = wb.temp
            p.tint = wb.tint
        }, commit: true)
        flashStatus(String(format: "Auto WB: Temp %+.0f, Tint %+.0f", wb.temp, wb.tint))
    }

    func createSnapshot(name: String? = nil) {
        guard let photoID = activePhotoID else { return }
        let trimmed = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? "Look \(snapshots.count + 1)" : trimmed
        let paramsSnap = editParams
        Task {
            if await catalog.createSnapshot(photoID: photoID, name: finalName, params: paramsSnap) != nil {
                let list = await catalog.fetchSnapshots(photoID: photoID)
                if activePhotoID == photoID {
                    snapshots = list
                }
                flashStatus("Saved snapshot '\(finalName)'")
            }
        }
    }

    func applySnapshot(_ snap: SnapshotItem) {
        userModifiedDuringLoad = true
        editParams = snap.params
        activePresetID = 0
        activePresetBase = nil
        presetAmount = 1.0
        scheduleRender(interactive: false)
        commitUndoSnapshot()
        flashStatus("Restored '\(snap.name)'")
    }

    func deleteSnapshot(_ snap: SnapshotItem) {
        guard let photoID = activePhotoID else { return }
        Task {
            await catalog.deleteSnapshot(id: snap.id)
            let list = await catalog.fetchSnapshots(photoID: photoID)
            if activePhotoID == photoID {
                snapshots = list
            }
        }
    }

    func copyImageToClipboard() {
        guard let src = workingProxy else { return }
        let paramsSnap = editParams
        let applyCrop = !isCropToolExpanded
        Task { [weak self] in
            let cg: CGImage? = await Task.detached(priority: .userInitiated) {
                guard let processed = src.process(params: paramsSnap, applyCrop: applyCrop) else { return nil }
                return processed.toCGImage(showClipping: false)
            }.value
            guard let self else { return }
            guard let cg else {
                self.flashStatus("Failed to copy image")
                return
            }
            let ns = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects([ns])
            self.flashStatus("Image copied to clipboard (\(cg.width)×\(cg.height))")
        }
    }

    func copyHexToClipboard(_ hex: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(hex, forType: .string)
        flashStatus("Copied \(hex)")
    }

    func jumpToTool(_ flag: UInt32) {
        ensureActivePhotoLoaded()
        mode = .edit
        requestedExpandTool = flag
    }

    // MARK: - Geolocation Organization (EXIF GPS + GeoCLIP ONNX Shoot Consensus)

    func cancelGeoOrganize() {
        geoTask?.cancel()
        geoTask = nil
        isOrganizingGeo = false
        geoStatusText = ""
        flashStatus("Location organization cancelled")
    }

    func organizePhotosByLocation() {
        guard !isOrganizingGeo else { return }
        isOrganizingGeo = true
        geoProgress = 0
        geoTotal = 0
        geoStatusText = "Scanning catalog..."

        let cat = catalog
        geoTask = Task { [weak self] in
            let allPhotos = await cat.fetchPhotos(
                view: .all, search: "", minRating: 0, flagFilter: -2,
                rawOnly: false, editedOnly: false, sortField: .added, sortDesc: false
            )
            guard let self, !Task.isCancelled else { return }

            // Pass 1: Photos with exact EXIF GPS needing reverse geocoding
            let exifNeed = allPhotos.filter { $0.hasGPS && $0.geoSource == 1 && $0.locationLabel.isEmpty }
            // Pass 2: Photos without GPS grouped into shoots by (folderPath, day)
            let noGPS = allPhotos.filter { !$0.hasGPS && $0.locationLabel.isEmpty }
            var shoots: [String: [PhotoItem]] = [:]
            for p in noGPS {
                let day = p.dateTaken.count >= 10 ? String(p.dateTaken.prefix(10)) : "undated"
                shoots["\(p.folderPath)|\(day)", default: []].append(p)
            }
            let shootList = shoots.sorted { $0.value.count > $1.value.count }.map(\.value)

            let totalSteps = exifNeed.count + (hasGeoCLIP ? shootList.count : 0)
            guard totalSteps > 0 else {
                self.isOrganizingGeo = false
                self.flashStatus(hasGeoCLIP ? "All photos already have locations" : "No EXIF GPS found (GeoCLIP model missing)")
                return
            }
            self.geoTotal = totalSteps
            var done = 0

            // Pass 1: EXIF GPS
            for photo in exifNeed {
                if Task.isCancelled { break }
                self.geoStatusText = "EXIF: \(photo.filename)"
                let resolved = await ReverseGeocoder.resolve(lat: photo.gpsLat, lon: photo.gpsLon, catalog: cat)
                await cat.setPhotoLocation(
                    photoID: photo.id, lat: photo.gpsLat, lon: photo.gpsLon,
                    geoSource: 1, confidence: 1.0,
                    country: resolved.country, city: resolved.city, label: resolved.label
                )
                done += 1
                self.geoProgress = done
                if done % 5 == 0 {
                    await self.refreshCatalog()
                }
            }

            // Pass 2: GeoCLIP AI with shoot-level consensus
            if hasGeoCLIP && !Task.isCancelled {
                for shoot in shootList {
                    if Task.isCancelled { break }
                    let folderName = (shoot[0].folderPath as NSString).lastPathComponent
                    self.geoStatusText = "GeoCLIP: \(folderName) (\(shoot.count) photos)"

                    let maxSamples = min(6, shoot.count)
                    var samples: [PhotoItem] = []
                    for i in 0..<maxSamples {
                        let idx = (maxSamples == 1) ? 0 : (i * (shoot.count - 1)) / (maxSamples - 1)
                        samples.append(shoot[idx])
                    }
                    let samplePaths = samples.map { !$0.thumbPath.isEmpty && FileManager.default.fileExists(atPath: $0.thumbPath) ? $0.thumbPath : $0.path }

                    let consensus: (lat: Double, lon: Double, confidence: Float, country: String, city: String, label: String)? =
                        await Task.detached(priority: .utility) {
                            var preds: [GeoPrediction] = []
                            var embeds: [[Float]] = []
                            for sp in samplePaths {
                                guard let img = ManagedImage.loadThumbnail(path: sp, maxDim: 320) else { continue }
                                if let emb = AIEngine.clipEmbed(image: img) {
                                    embeds.append(emb)
                                }
                                if let pred = AIEngine.geolocate(image: img) {
                                    preds.append(pred)
                                }
                            }
                            if let centroid = Self.normalizeCentroid(embeds),
                               let proto = await cat.matchGeoPrototype(embed: centroid, minCosine: 0.68) {
                                return (proto.lat, proto.lon, min(0.99, proto.similarity), proto.country, proto.city, proto.label)
                            }
                            if let c = Self.computeGeoConsensus(preds) {
                                return (c.lat, c.lon, c.confidence, "", "", "")
                            }
                            return nil
                        }.value

                    if let c = consensus, c.confidence >= Self.minGeoConfidence {
                        let resolved: (country: String, city: String, label: String)
                        if !c.label.isEmpty {
                            resolved = (c.country, c.city, c.label)
                        } else {
                            resolved = await ReverseGeocoder.resolve(lat: c.lat, lon: c.lon, catalog: cat)
                        }
                        for p in shoot {
                            await cat.setPhotoLocation(
                                photoID: p.id, lat: c.lat, lon: c.lon,
                                geoSource: 2, confidence: c.confidence,
                                country: resolved.country, city: resolved.city, label: resolved.label
                            )
                        }
                    }

                    done += 1
                    self.geoProgress = done
                    await self.refreshCatalog()
                }
            }

            self.isOrganizingGeo = false
            self.geoStatusText = ""
            await self.refreshCatalog()
            self.flashStatus("Grouped photos into \(self.locations.count) location(s)")
        }
    }

    func detectLocationForActivePhoto() {
        guard let photo = activePhoto else { return }
        let hasExactEXIF = photo.hasGPS && photo.geoSource == 1
        guard hasExactEXIF || hasGeoCLIP else {
            flashStatus("No EXIF GPS and GeoCLIP model unavailable")
            return
        }
        let cat = catalog
        flashStatus("Detecting location for \(photo.filename)...")
        Task { [weak self] in
            var lat = photo.gpsLat
            var lon = photo.gpsLon
            var src = 1
            var conf: Float = 1.0
            var resolved: (country: String, city: String, label: String)?

            if !hasExactEXIF {
                let targetPath = !photo.thumbPath.isEmpty && FileManager.default.fileExists(atPath: photo.thumbPath) ? photo.thumbPath : photo.path
                let outcome = await Task.detached(priority: .userInitiated) { () -> (GeoProtoMatch?, GeoPrediction?) in
                    guard let img = ManagedImage.loadThumbnail(path: targetPath, maxDim: 320) else { return (nil, nil) }
                    if let emb = AIEngine.clipEmbed(image: img),
                       let proto = await cat.matchGeoPrototype(embed: emb, minCosine: 0.68) {
                        return (proto, nil)
                    }
                    return (nil, AIEngine.geolocate(image: img))
                }.value
                if let proto = outcome.0 {
                    lat = proto.lat; lon = proto.lon; src = 2; conf = min(0.99, proto.similarity)
                    resolved = (proto.country, proto.city, proto.label)
                } else if let pred = outcome.1, pred.confidence >= Self.minGeoConfidence {
                    lat = pred.lat; lon = pred.lon; src = 2; conf = pred.confidence
                } else {
                    self?.flashStatus("Not sure where this is. Set the location by hand.")
                    return
                }
            }

            let finalPlace: (country: String, city: String, label: String)
            if let resolved {
                finalPlace = resolved
            } else {
                finalPlace = await ReverseGeocoder.resolve(lat: lat, lon: lon, catalog: cat)
            }
            await cat.setPhotoLocation(
                photoID: photo.id, lat: lat, lon: lon,
                geoSource: src, confidence: conf,
                country: finalPlace.country, city: finalPlace.city, label: finalPlace.label
            )
            await self?.refreshCatalog()
            self?.flashStatus("Location: \(finalPlace.label)")
        }
    }

    func openGeoCorrection(for photo: PhotoItem? = nil, locationLabel: String? = nil) {
        let targetPhoto = photo ?? activePhoto
        geoCorrectionContext = GeoCorrectionContext(
            photoID: targetPhoto?.id,
            folderPath: targetPhoto?.folderPath,
            currentLocationLabel: locationLabel ?? targetPhoto?.locationLabel ?? "",
            selectedIDs: selectedPhotoIDs
        )
    }

    func applyGeoCorrection(
        place: ResolvedGeoPlace,
        scope: GeoCorrectionScope,
        teachAI: Bool,
        context: GeoCorrectionContext
    ) {
        let cat = catalog
        Task { [weak self] in
            let all = await cat.fetchPhotos(
                view: .all, search: "", minRating: 0, flagFilter: -2,
                rawOnly: false, editedOnly: false, sortField: .added, sortDesc: false
            )
            let targets: [PhotoItem]
            switch scope {
            case .sameLocation:
                targets = all.filter { !$0.locationLabel.isEmpty && $0.locationLabel == context.currentLocationLabel }
            case .sameFolder:
                targets = context.folderPath.map { fp in all.filter { $0.folderPath == fp } } ?? []
            case .selected:
                targets = all.filter { context.selectedIDs.contains($0.id) }
            case .singlePhoto:
                targets = context.photoID.map { id in all.filter { $0.id == id } } ?? []
            }
            guard !targets.isEmpty else { return }

            for p in targets {
                await cat.setPhotoLocation(
                    photoID: p.id, lat: place.lat, lon: place.lon,
                    geoSource: 3, confidence: 1.0,
                    country: place.country, city: place.city, label: place.label
                )
            }

            var learnedCount = 0
            if teachAI && AIEngine.hasGeoCLIP {
                let sampleCount = min(6, targets.count)
                var samplePaths: [String] = []
                for i in 0..<sampleCount {
                    let idx = (sampleCount == 1) ? 0 : (i * (targets.count - 1)) / (sampleCount - 1)
                    let p = targets[idx]
                    samplePaths.append(!p.thumbPath.isEmpty && FileManager.default.fileExists(atPath: p.thumbPath) ? p.thumbPath : p.path)
                }
                let embeds: [[Float]] = await Task.detached(priority: .userInitiated) {
                    var out: [[Float]] = []
                    for sp in samplePaths {
                        if let img = ManagedImage.loadThumbnail(path: sp, maxDim: 320),
                           let emb = AIEngine.clipEmbed(image: img) {
                            out.append(emb)
                        }
                    }
                    return out
                }.value
                for emb in embeds {
                    await cat.addGeoPrototype(
                        embed: emb, lat: place.lat, lon: place.lon,
                        country: place.country, city: place.city, label: place.label
                    )
                    learnedCount += 1
                }
                if embeds.count >= 2, let centroid = Self.normalizeCentroid(embeds) {
                    await cat.addGeoPrototype(
                        embed: centroid, lat: place.lat, lon: place.lon,
                        country: place.country, city: place.city, label: place.label
                    )
                }
            }

            guard let self else { return }
            await self.refreshCatalog()
            if learnedCount > 0 {
                self.flashStatus("Set \(place.label) (\(targets.count) photos) · AI taught")
            } else {
                self.flashStatus("Set \(place.label) (\(targets.count) photos)")
            }
        }
    }

    func clearLearnedGeoPrototypes() {
        Task { [weak self] in
            guard let self else { return }
            await self.catalog.clearGeoPrototypes()
            self.geoPrototypeCount = 0
            self.flashStatus("Cleared learned AI locations")
        }
    }

    nonisolated private static func normalizeCentroid(_ vectors: [[Float]]) -> [Float]? {
        guard let first = vectors.first, first.count == 768 else { return nil }
        var sum = [Float](repeating: 0, count: 768)
        for v in vectors where v.count == 768 {
            for i in 0..<768 { sum[i] += v[i] }
        }
        var norm2 = 0.0
        for i in 0..<768 { norm2 += Double(sum[i]) * Double(sum[i]) }
        guard norm2 > 1e-12 else { return nil }
        let inv = Float(1.0 / sqrt(norm2))
        for i in 0..<768 { sum[i] *= inv }
        return sum
    }

    /// Below this GeoCLIP is guessing; an empty location beats a wrong one
    nonisolated static let minGeoConfidence: Float = 0.05

    nonisolated static func computeGeoConsensus(_ preds: [GeoPrediction]) -> (lat: Double, lon: Double, confidence: Float)? {
        guard !preds.isEmpty else { return nil }
        if preds.count == 1 {
            return (preds[0].lat, preds[0].lon, preds[0].confidence)
        }
        // Pool all top-k candidates weighted by sharpened probability * prediction confidence
        var all: [(lat: Double, lon: Double, w: Double)] = []
        for p in preds {
            let pw = Double(max(0.15, p.confidence))
            for i in 0..<min(p.topkCoords.count, p.topkProbs.count) {
                let prob = Double(max(0, p.topkProbs[i]))
                all.append((p.topkCoords[i].0, p.topkCoords[i].1, pow(prob, 1.5) * pw))
            }
        }
        guard !all.isEmpty else { return nil }

        // Tighter density cluster (<= 55 km) so neighboring ranges don't smear into Yosemite
        var bestScore = -1.0
        var bestLat = all[0].lat
        var bestLon = all[0].lon
        for cand in all.prefix(60) {
            var score = 0.0
            var wLat = 0.0, wLon = 0.0
            for other in all {
                let d = haversineKm(cand.lat, cand.lon, other.lat, other.lon)
                if d <= 55.0 {
                    let kw = other.w * exp(-d / 28.0)
                    score += kw
                    wLat += other.lat * kw
                    wLon += other.lon * kw
                }
            }
            if score > bestScore && score > 1e-6 {
                bestScore = score
                bestLat = wLat / score
                bestLon = wLon / score
            }
        }
        let avgConf = preds.map(\.confidence).reduce(0, +) / Float(preds.count)
        let boostConf = min(0.98, avgConf * 1.12)
        return (bestLat, bestLon, boostConf)
    }

    nonisolated private static func haversineKm(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let d2r = Double.pi / 180.0
        let dlat = (lat2 - lat1) * d2r
        let dlon = (lon2 - lon1) * d2r
        let a = sin(dlat * 0.5) * sin(dlat * 0.5)
            + cos(lat1 * d2r) * cos(lat2 * d2r) * sin(dlon * 0.5) * sin(dlon * 0.5)
        return 6371.0 * 2.0 * atan2(sqrt(a), sqrt(max(0.0, 1.0 - a)))
    }

    func armFilterWash(direction: Float = 1.0) {
        guard mode != .catalog, let current = renderedImage else { return }
        pendingFilterWash = (fromImage: pendingFilterWash?.fromImage ?? current, direction: direction)
    }

    func clearFilterWash(matching id: UInt64) {
        if activeFilterWash?.id == id {
            activeFilterWash = nil
        }
    }

    func scheduleRender(interactive: Bool = false) {
        highResWorkItem?.cancel()
        guard let targetProxy = interactive ? (interactiveProxy ?? workingProxy) : workingProxy else { return }
        if interactive {
            zoomTiles.invalidateEdits(isInteractive: true)
        }
        if isRendering {
            renderDirty = true
            renderDirtyInteractive = interactive
            return
        }
        isRendering = true
        renderDirty = false

        let paramsSnapshot = editParams
        let applyCrop = !isCropToolExpanded
        let clipping = showClippingOverlay
        let focusMask = showFocusMask
        let hdr = hdrDisplayEnabled
        let photoID = proxyPhotoID

        renderQueue.async { [weak self] in
            let processed = interactive
                ? targetProxy.processInteractive(params: paramsSnapshot, applyCrop: applyCrop)
                : targetProxy.process(params: paramsSnapshot, applyCrop: applyCrop)
            let cg: CGImage?
            if let proc = processed {
                if hdr && !clipping && !focusMask {
                    cg = makeHDRCGImage(from: proc) ?? proc.toCGImage(showClipping: false, showFocusMask: false)
                } else {
                    cg = proc.toCGImage(showClipping: clipping, showFocusMask: focusMask)
                }
            } else {
                cg = nil
            }
            let hist = interactive ? nil : processed?.computeHistogram()
            let scope = interactive ? nil : processed?.computeVectorscope()
            DispatchQueue.main.async {
                guard let self else { return }
                self.isRendering = false
                if self.proxyPhotoID == photoID {
                    if let cg {
                        self.renderedImage = cg
                        if !interactive {
                            self.renderedProxyImage = processed
                            self.zoomTiles.invalidateEdits(isInteractive: false, proxyRendered: processed, frameSource: targetProxy, params: paramsSnapshot)
                        }
                        if !interactive, let pending = self.pendingFilterWash {
                            self.pendingFilterWash = nil
                            if pending.fromImage !== cg
                                && pending.fromImage.width == cg.width
                                && pending.fromImage.height == cg.height
                                && FilterWashMetalEngine.shared.isAvailable {
                                self.filterWashCounter &+= 1
                                let seed = Float((self.filterWashCounter &* 2654435761) % 10000) / 10000.0
                                self.activeFilterWash = FilterWashTransition(
                                    id: self.filterWashCounter,
                                    fromImage: pending.fromImage,
                                    toImage: cg,
                                    direction: pending.direction,
                                    seed: seed
                                )
                            }
                        }
                    }
                    if let hist { self.histogram = hist }
                    if let scope { self.displayStore.vectorscope = scope }
                    if !interactive && self.showMaskOverlay {
                        self.refreshMaskOverlay()
                    }
                }
                if self.renderDirty {
                    let nextInt = self.renderDirtyInteractive
                    self.renderDirty = false
                    self.scheduleRender(interactive: nextInt)
                }
            }
        }

        // If interactive drag paused, settle to crisp high-res render + histogram after 100ms
        if interactive {
            let work = DispatchWorkItem { [weak self] in
                self?.scheduleRender(interactive: false)
            }
            highResWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.10, execute: work)
        }
    }

    // MARK: - Edit Mutations, Undo/Redo & Persistence

    func updateParams(_ mutate: (inout pc_edit_params_t) -> Void, commit: Bool = false, syncSelection: Bool = true) {
        endHoverPreview()
        hoverPreviewCache.removeAll()
        userModifiedDuringLoad = true
        let before = editParams
        var params = before
        mutate(&params)
        params.followGeometry(from: before, photoSize: photoSize)
        editParams = params
        scheduleRender(interactive: !commit)
        if commit {
            commitUndoSnapshot(syncSelection: syncSelection)
        } else {
            scheduleSave()
        }
    }

    /// The open photo without its crop
    var photoSize: PhotoSize {
        if proxyPhotoID == activePhotoID, let img = workingProxy ?? interactiveProxy { return img.size }
        return activePhoto.map(\.uncroppedSize) ?? PhotoSize(3, 2)
    }

    /// Crop frame while it is being dragged; the caller commits when the drag ends
    func dragCrop(to rect: CGRect) {
        let before = editParams
        var params = before
        params.crop_x = Float(rect.minX)
        params.crop_y = Float(rect.minY)
        params.crop_w = Float(rect.width)
        params.crop_h = Float(rect.height)
        params.followGeometry(from: before, photoSize: photoSize)
        editParams = params
    }

    /// Portrait findings where they are in the photo as cropped now
    var framedPortraitReport: PortraitReport? {
        portraitReport?.placed(in: editParams, photoSize: photoSize)
    }

    func applyDodgeBurnAt(nx: Float, ny: Float, commit: Bool = false) {
        let radius = Float(max(0.02, min(0.32, dodgeBurnBrushSize / 260.0)))
        let strengthMag = Float(max(0.05, min(1.0, dodgeBurnStrength / 100.0))) * 0.55

        updateParams({ p in
            let maxCount = Int(PC_MAX_DB_STROKES)
            var count = max(0, min(Int(p.dodge_burn_count), maxCount))

            if dodgeBurnMode == 2 {
                // Erase strokes whose center is inside brush radius
                withUnsafeMutablePointer(to: &p.dodge_burn_strokes) { tuplePtr in
                    let base = UnsafeMutableRawPointer(tuplePtr).assumingMemoryBound(to: pc_db_stroke_t.self)
                    var writeIdx = 0
                    for i in 0..<count {
                        let s = base[i]
                        let dx = s.x - nx, dy = s.y - ny
                        if dx * dx + dy * dy > radius * radius * 1.4 {
                            base[writeIdx] = s
                            writeIdx += 1
                        }
                    }
                    count = writeIdx
                }
                p.dodge_burn_count = Int32(count)
                return
            }

            let signed = (dodgeBurnMode == 0) ? strengthMag : -strengthMag
            let stroke = pc_db_stroke_t(x: nx, y: ny, radius: radius, strength: signed)

            withUnsafeMutablePointer(to: &p.dodge_burn_strokes) { tuplePtr in
                let base = UnsafeMutableRawPointer(tuplePtr).assumingMemoryBound(to: pc_db_stroke_t.self)
                // Skip nearly identical dab right on top of the previous stroke
                if count > 0 {
                    let prev = base[count - 1]
                    let dx = prev.x - nx, dy = prev.y - ny
                    if dx * dx + dy * dy < (radius * 0.25) * (radius * 0.25) && (prev.strength * signed > 0) {
                        return
                    }
                }
                if count < maxCount {
                    base[count] = stroke
                    count += 1
                } else {
                    base[maxCount - 1] = stroke
                }
            }
            p.dodge_burn_count = Int32(count)
        }, commit: commit)
    }

    func commitUndoSnapshot(syncSelection: Bool = true) {
        let prev = lastCommittedParams
        let cur = editParams
        lastCommitAddedStep = !paramsRoughlyEqual(prev, cur)
        if lastCommitAddedStep {
            undoStack.append(prev)
            let open = historyPhotoID
            // A new edit replaces whatever had been undone, including its effect on other photos
            batchSteps.removeAll { $0.photoID == open && $0.depth >= undoStack.count }
            if undoStack.count > 40 {
                undoStack.removeFirst()
                for i in batchSteps.indices where batchSteps[i].photoID == open { batchSteps[i].depth -= 1 }
                batchSteps.removeAll { $0.depth < 1 }
            }
            redoStack.removeAll()
            lastCommittedParams = cur
            if syncSelection, selectedPhotoIDs.count > 1,
               let aid = activePhotoID, selectedPhotoIDs.contains(aid) {
                let changed = cur.changedGroups(comparedTo: prev)
                if changed.anySelected {
                    let sizes = photoSizes(of: selectedPhotoIDs)
                    applyToOtherSelected { id, existing, preset in
                        (existing.applying(from: cur, mask: changed, photoSize: sizes[id] ?? PhotoSize(3, 2)), preset)
                    }
                }
            }
        }
        scheduleSave()
    }

    /// Changes the other selected photos as part of the edit just committed to the open one
    private func applyToOtherSelected(
        completion: (@MainActor () -> Void)? = nil,
        _ change: @escaping @Sendable (Int64, pc_edit_params_t, (id: Int64, amount: Float)) -> (pc_edit_params_t, (id: Int64, amount: Float))
    ) {
        let others = selectedPhotoIDs.subtracting(activePhotoID.map { [$0] } ?? [])
        guard !others.isEmpty else { return }
        applyBatch(to: Array(others), recordStep: true, completion: completion, change)
    }

    /// Saves changed edits for several photos and remembers what each one had before.
    /// Batches run one after another, so a quick undo always sees the finished batch.
    private func applyBatch(
        to ids: [Int64],
        recordStep: Bool,
        completion: (@MainActor () -> Void)? = nil,
        _ change: @escaping @Sendable (Int64, pc_edit_params_t, (id: Int64, amount: Float)) -> (pc_edit_params_t, (id: Int64, amount: Float))
    ) {
        let catalogRef = catalog
        let previous = batchHistoryTask
        let work = Task.detached(priority: .userInitiated) { () -> [BatchEdit] in
            await previous?.value
            var edits: [BatchEdit] = []
            for id in ids {
                let (existing, pid, amt) = await catalogRef.loadEdits(photoID: id)
                let (merged, preset) = change(id, existing, (pid, amt))
                catalogRef.saveEdits(photoID: id, params: merged, presetID: preset.id, presetAmount: preset.amount)
                edits.append(BatchEdit(photoID: id, before: existing, after: merged,
                                       beforePreset: (pid, amt), afterPreset: preset))
            }
            return edits
        }
        if recordStep, lastCommitAddedStep, let open = historyPhotoID {
            batchSteps.append(BatchStep(photoID: open, depth: undoStack.count, work: work))
        }
        batchHistoryTask = Task { [weak self] in
            let edits = await work.value
            guard let self else { return }
            for e in edits { self.recordExternalEdit(e.photoID, before: e.before, after: e.after) }
            await self.refreshCatalog()
            completion?()
        }
    }

    /// Lets a photo changed from elsewhere undo that change once it is opened
    private func recordExternalEdit(_ id: Int64, before: pc_edit_params_t, after: pc_edit_params_t) {
        guard id != historyPhotoID, !paramsRoughlyEqual(before, after) else { return }
        var h = editHistories[id] ?? EditHistory(undo: [], redo: [], current: before)
        if !paramsRoughlyEqual(h.current, before) { h.undo.append(h.current) }
        h.undo.append(before)
        if h.undo.count > 40 { h.undo.removeFirst(h.undo.count - 40) }
        h.redo = []
        h.current = after
        storeEditHistory(h, for: id)
    }

    private func storeEditHistory(_ history: EditHistory, for id: Int64) {
        editHistories[id] = history
        editHistoryOrder.removeAll { $0 == id }
        editHistoryOrder.append(id)
        while editHistoryOrder.count > 60 {
            editHistories.removeValue(forKey: editHistoryOrder.removeFirst())
        }
    }

    private func switchEditHistory(to photoID: Int64) {
        guard historyPhotoID != photoID else { return }
        if let old = historyPhotoID, !(undoStack.isEmpty && redoStack.isEmpty) {
            storeEditHistory(EditHistory(undo: undoStack, redo: redoStack, current: lastCommittedParams), for: old)
        }
        historyPhotoID = photoID
        let kept = editHistories.removeValue(forKey: photoID)
        editHistoryOrder.removeAll { $0 == photoID }
        undoStack = kept?.undo ?? []
        redoStack = kept?.redo ?? []
        lastCommittedParams = kept?.current ?? .makeDefault()
    }

    /// Edits saved since the history was put away (Sync, AI Magic, XMP…) become one more undo step
    private func reconcileEditHistory(photoID: Int64, saved: pc_edit_params_t) {
        guard historyPhotoID == photoID, !(undoStack.isEmpty && redoStack.isEmpty),
              !paramsRoughlyEqual(lastCommittedParams, saved) else { return }
        undoStack.append(lastCommittedParams)
        redoStack = []
        batchSteps.removeAll { $0.photoID == photoID && $0.depth >= undoStack.count }
    }

    /// Moves the photos of every batch step between two places in the open photo's history.
    /// A photo edited since then keeps its newer edits.
    private func moveBatchSteps(from old: Int, to new: Int) {
        let undoing = new < old
        let lower = min(old, new), upper = max(old, new)
        var steps = batchSteps.filter { $0.photoID == historyPhotoID && $0.depth > lower && $0.depth <= upper }
        guard !steps.isEmpty else { return }
        steps.sort { undoing ? $0.depth > $1.depth : $0.depth < $1.depth }
        let catalogRef = catalog
        let previous = batchHistoryTask
        batchHistoryTask = Task { [weak self] in
            await previous?.value
            var moved = Set<Int64>()
            var kept = Set<Int64>()
            for step in steps {
                for e in await step.work.value {
                    guard let self else { return }
                    let (now, _, _) = await catalogRef.loadEdits(photoID: e.photoID)
                    let (from, to) = undoing ? (e.after, e.before) : (e.before, e.after)
                    guard self.paramsRoughlyEqual(now, from), e.photoID != self.activePhotoID else {
                        kept.insert(e.photoID)
                        continue
                    }
                    let preset = undoing ? e.beforePreset : e.afterPreset
                    catalogRef.saveEdits(photoID: e.photoID, params: to, presetID: preset.id, presetAmount: preset.amount)
                    self.recordExternalEdit(e.photoID, before: now, after: to)
                    moved.insert(e.photoID)
                }
            }
            guard let self else { return }
            await self.refreshCatalog()
            kept.subtract(moved)
            guard !(moved.isEmpty && kept.isEmpty) else { return }
            self.flashStatus("\(undoing ? "Undid" : "Redid") the edit on \(moved.count) more photo(s)"
                + (kept.isEmpty ? "" : " · \(kept.count) edited since then kept"))
        }
    }

    func undo() {
        guard let prev = undoStack.popLast() else { return }
        moveBatchSteps(from: undoStack.count + 1, to: undoStack.count)
        PCHaptics.alignment()
        endHoverPreview()
        hoverPreviewCache.removeAll()
        redoStack.append(editParams)
        editParams = prev
        lastCommittedParams = prev
        scheduleRender()
        scheduleSave()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        moveBatchSteps(from: undoStack.count, to: undoStack.count + 1)
        PCHaptics.alignment()
        endHoverPreview()
        hoverPreviewCache.removeAll()
        undoStack.append(editParams)
        editParams = next
        lastCommittedParams = next
        scheduleRender()
        scheduleSave()
    }

    struct EditHistoryStep: Identifiable {
        let id: Int
        let label: String
        let isCurrent: Bool
        let isUndone: Bool
    }

    var editHistorySteps: [EditHistoryStep] {
        let currentIdx = undoStack.count
        let timeline = undoStack + [editParams] + redoStack.reversed()
        guard !timeline.isEmpty else { return [] }
        return timeline.indices.map { i in
            let label: String
            if i == 0 {
                label = timeline[0].isIdentity ? "Original" : "Initial"
            } else {
                label = describeEditStep(from: timeline[i - 1], to: timeline[i])
            }
            return EditHistoryStep(
                id: i,
                label: label,
                isCurrent: i == currentIdx,
                isUndone: i > currentIdx
            )
        }
    }

    func revertToHistoryIndex(_ index: Int) {
        let timeline = undoStack + [editParams] + redoStack.reversed()
        guard index >= 0 && index < timeline.count && index != undoStack.count else { return }
        moveBatchSteps(from: undoStack.count, to: index)
        undoStack = Array(timeline[0..<index])
        editParams = timeline[index]
        lastCommittedParams = editParams
        redoStack = Array(timeline[(index + 1)...].reversed())
        if editParams.isIdentity {
            activePresetID = 0
            activeAIStyleID = nil
            activeAIFiveK = false
            activePresetBase = nil
            presetAmount = 1.0
        }
        scheduleRender(interactive: false)
        scheduleSave()
    }

    private func toolDisplayName(for flag: UInt32) -> String {
        switch flag {
        case UInt32(PC_TOOL_DEVELOP): return "Develop"
        case UInt32(PC_TOOL_ENHANCE): return "Enhance"
        case UInt32(PC_TOOL_CROP): return "Crop"
        case UInt32(PC_TOOL_STRUCTURE): return "Structure"
        case UInt32(PC_TOOL_COLOR): return "Color"
        case UInt32(PC_TOOL_BW): return "B&W"
        case UInt32(PC_TOOL_DETAILS): return "Details"
        case UInt32(PC_TOOL_DENOISE): return "Denoise"
        case UInt32(PC_TOOL_VIGNETTE): return "Vignette"
        case UInt32(PC_TOOL_RELIGHT): return "Relight"
        case UInt32(PC_TOOL_ATMOSPHERE): return "Atmosphere"
        case UInt32(PC_TOOL_LANDSCAPE): return "Landscape"
        case UInt32(PC_TOOL_SUNRAYS): return "Sunrays"
        case UInt32(PC_TOOL_DRAMATIC): return "Dramatic"
        case UInt32(PC_TOOL_GLOW): return "Glow"
        case UInt32(PC_TOOL_MATTE): return "Matte"
        case UInt32(PC_TOOL_HIGH_KEY): return "High Key"
        case UInt32(PC_TOOL_MOOD): return "Mood"
        case UInt32(PC_TOOL_TONING): return "Toning"
        case UInt32(PC_TOOL_GRAIN): return "Grain"
        case UInt32(PC_TOOL_SUPERCONTRAST): return "Supercontrast"
        case UInt32(PC_TOOL_COLOR_HARMONY): return "Color Harmony"
        case UInt32(PC_TOOL_DODGE_BURN): return "Dodge & Burn"
        case UInt32(PC_TOOL_AI_RETOUCH): return "AI Retouch"
        case UInt32(PC_TOOL_PORTRAIT): return "Portrait"
        case UInt32(PC_TOOL_CALIBRATION): return "Calibration"
        case UInt32(PC_TOOL_POINT_COLOR): return "Point Color"
        case UInt32(PC_TOOL_MASKS): return "Masks"
        case UInt32(PC_TOOL_LENS_BLUR): return "Lens Blur"
        case UInt32(PC_TOOL_ERASE): return "GenErase"
        case UInt32(PC_TOOL_AI_DENOISE): return "AI Denoise"
        default: return "Tool"
        }
    }

    func describeEditStep(from prev: pc_edit_params_t, to cur: pc_edit_params_t) -> String {
        func changed(_ a: Float, _ b: Float, eps: Float = 0.05) -> Bool {
            abs(a - b) > eps
        }

        func bytesDiffer<T>(_ a: T, _ b: T) -> Bool {
            withUnsafeBytes(of: a) { ab in
                withUnsafeBytes(of: b) { bb in
                    guard ab.count == bb.count else { return true }
                    guard ab.count > 0, let ap = ab.baseAddress, let bp = bb.baseAddress else { return false }
                    return memcmp(ap, bp, ab.count) != 0
                }
            }
        }

        var changedTools: [String] = []

        // 1. GenErase
        if cur.erase_stroke_count != prev.erase_stroke_count {
            if cur.erase_stroke_count == 0 && prev.erase_stroke_count > 0 {
                changedTools.append("GenErase · Clear")
            } else if cur.erase_stroke_count < prev.erase_stroke_count {
                changedTools.append("GenErase · Undo")
            } else {
                let added = cur.erase_stroke_count - prev.erase_stroke_count
                changedTools.append("GenErase (+\(added))")
            }
        } else if cur.erase_stroke_count > 0 && bytesDiffer(prev.erase_strokes, cur.erase_strokes) {
            changedTools.append("GenErase")
        }

        // 2. Masks
        if cur.mask_count > prev.mask_count {
            let m = cur.maskLayer(at: Int(cur.mask_count) - 1)
            let nm = cString(m.name)
            changedTools.append("Add \(nm.isEmpty ? "Mask" : nm)")
        } else if cur.mask_count < prev.mask_count {
            changedTools.append("Remove Mask")
        } else if cur.mask_count > 0 {
            for i in 0..<Int(cur.mask_count) {
                let pm = prev.maskLayer(at: i)
                let cm = cur.maskLayer(at: i)
                guard bytesDiffer(pm, cm) else { continue }
                let nm = cString(cm.name)
                let name = nm.isEmpty ? "Mask \(i + 1)" : nm

                if pm.stroke_count != cm.stroke_count {
                    if cm.stroke_count > pm.stroke_count && cm.stroke_count > 0 {
                        let lastStroke = cm.maskStroke(at: Int(cm.stroke_count) - 1)
                        changedTools.append("\(name) · \(lastStroke.erase != 0 ? "Erase" : "Brush")")
                    } else {
                        changedTools.append("\(name) · Brush")
                    }
                    continue
                }
                if pm.enabled != cm.enabled {
                    changedTools.append("\(name) · \(cm.enabled != 0 ? "Show" : "Hide")")
                    continue
                }
                if pm.inverted != cm.inverted {
                    changedTools.append("\(name) · Invert")
                    continue
                }
                if pm.combine_op != cm.combine_op {
                    changedTools.append("\(name) · Combine")
                    continue
                }

                var mDiffs: [String] = []
                if changed(pm.exposure, cm.exposure, eps: 0.005) { mDiffs.append(String(format: "Exposure %+.2f", cm.exposure)) }
                if changed(pm.contrast, cm.contrast) { mDiffs.append(String(format: "Contrast %+.0f", cm.contrast)) }
                if changed(pm.highlights, cm.highlights) { mDiffs.append(String(format: "Highlights %+.0f", cm.highlights)) }
                if changed(pm.shadows, cm.shadows) { mDiffs.append(String(format: "Shadows %+.0f", cm.shadows)) }
                if changed(pm.temperature, cm.temperature) { mDiffs.append(String(format: "Temp %+.0f", cm.temperature)) }
                if changed(pm.tint, cm.tint) { mDiffs.append(String(format: "Tint %+.0f", cm.tint)) }
                if changed(pm.saturation, cm.saturation) { mDiffs.append(String(format: "Sat %+.0f", cm.saturation)) }
                if changed(pm.structure, cm.structure) { mDiffs.append(String(format: "Structure %+.0f", cm.structure)) }
                if changed(pm.sharpen, cm.sharpen) { mDiffs.append(String(format: "Sharpen %.0f", cm.sharpen)) }
                if changed(pm.denoise, cm.denoise) { mDiffs.append(String(format: "Denoise %.0f", cm.denoise)) }
                if changed(pm.opacity, cm.opacity) { mDiffs.append(String(format: "Opacity %.0f%%", cm.opacity)) }
                if changed(pm.feather, cm.feather) { mDiffs.append(String(format: "Feather %.0f", cm.feather)) }
                if changed(pm.range_min, cm.range_min, eps: 0.005) || changed(pm.range_max, cm.range_max, eps: 0.005) ||
                    changed(pm.range_hue, cm.range_hue) || changed(pm.range_hue_width, cm.range_hue_width) {
                    mDiffs.append("Range")
                }
                if changed(pm.x0, cm.x0, eps: 0.002) || changed(pm.y0, cm.y0, eps: 0.002) ||
                    changed(pm.x1, cm.x1, eps: 0.002) || changed(pm.y1, cm.y1, eps: 0.002) ||
                    changed(pm.rx, cm.rx, eps: 0.002) || changed(pm.ry, cm.ry, eps: 0.002) {
                    mDiffs.append("Shape")
                }
                if mDiffs.count == 1 {
                    changedTools.append("\(name) · \(mDiffs[0])")
                } else {
                    changedTools.append(name)
                }
            }
        }

        // 3. Lens Blur
        let lensFocusChanged = changed(prev.lens_blur_focus_x, cur.lens_blur_focus_x, eps: 0.002) ||
            changed(prev.lens_blur_focus_y, cur.lens_blur_focus_y, eps: 0.002) ||
            changed(prev.lens_blur_focus_depth, cur.lens_blur_focus_depth, eps: 0.005)
        var lensDiffs: [String] = []
        if changed(prev.lens_blur_amount, cur.lens_blur_amount) {
            lensDiffs.append("Lens Blur \(Int(cur.lens_blur_amount.rounded()))")
        }
        if changed(prev.lens_blur_focus_range, cur.lens_blur_focus_range) {
            lensDiffs.append("Focus Range \(Int(cur.lens_blur_focus_range.rounded()))")
        }
        if changed(prev.lens_blur_bokeh_boost, cur.lens_blur_bokeh_boost) {
            lensDiffs.append("Bokeh Boost \(Int(cur.lens_blur_bokeh_boost.rounded()))")
        }
        if lensFocusChanged {
            changedTools.append("Lens Focus Point")
        } else if lensDiffs.count == 1 {
            changedTools.append(lensDiffs[0])
        } else if lensDiffs.count > 1 {
            changedTools.append("Lens Blur")
        }

        // 4. Portrait Retouch
        var portraitDiffs: [String] = []
        if prev.heal_spot_count != cur.heal_spot_count || bytesDiffer(prev.heal_spots, cur.heal_spots) {
            portraitDiffs.append("Blemishes (\(cur.heal_spot_count))")
        } else if changed(prev.portrait_blemish_amount, cur.portrait_blemish_amount) {
            portraitDiffs.append("Blemishes \(Int(cur.portrait_blemish_amount.rounded()))")
        }
        if changed(prev.portrait_skin_smooth, cur.portrait_skin_smooth) {
            portraitDiffs.append("Skin Smooth \(Int(cur.portrait_skin_smooth.rounded()))")
        }
        if changed(prev.portrait_eye_enhance, cur.portrait_eye_enhance) {
            portraitDiffs.append("Eyes \(Int(cur.portrait_eye_enhance.rounded()))")
        }
        if changed(prev.portrait_undereye, cur.portrait_undereye) {
            portraitDiffs.append("Under-Eye \(Int(cur.portrait_undereye.rounded()))")
        }
        if changed(prev.portrait_face_light, cur.portrait_face_light) {
            portraitDiffs.append("Face Light \(Int(cur.portrait_face_light.rounded()))")
        }
        if portraitDiffs.count == 1 {
            changedTools.append(portraitDiffs[0])
        } else if portraitDiffs.count > 1 {
            changedTools.append("Portrait Retouch")
        }

        // 5. AI Denoise
        if changed(prev.ai_denoise_amount, cur.ai_denoise_amount) {
            changedTools.append("AI Denoise \(Int(cur.ai_denoise_amount.rounded()))")
        }

        // 6. Camera Calibration
        var calDiffs: [String] = []
        if changed(prev.cal_shadow_tint, cur.cal_shadow_tint) { calDiffs.append(String(format: "Cal Shadow Tint %+.0f", cur.cal_shadow_tint)) }
        if changed(prev.cal_red_hue, cur.cal_red_hue) { calDiffs.append(String(format: "Cal Red Hue %+.0f", cur.cal_red_hue)) }
        if changed(prev.cal_red_sat, cur.cal_red_sat) { calDiffs.append(String(format: "Cal Red Sat %+.0f", cur.cal_red_sat)) }
        if changed(prev.cal_green_hue, cur.cal_green_hue) { calDiffs.append(String(format: "Cal Green Hue %+.0f", cur.cal_green_hue)) }
        if changed(prev.cal_green_sat, cur.cal_green_sat) { calDiffs.append(String(format: "Cal Green Sat %+.0f", cur.cal_green_sat)) }
        if changed(prev.cal_blue_hue, cur.cal_blue_hue) { calDiffs.append(String(format: "Cal Blue Hue %+.0f", cur.cal_blue_hue)) }
        if changed(prev.cal_blue_sat, cur.cal_blue_sat) { calDiffs.append(String(format: "Cal Blue Sat %+.0f", cur.cal_blue_sat)) }
        if calDiffs.count == 1 {
            changedTools.append(calDiffs[0])
        } else if calDiffs.count > 1 {
            changedTools.append("Calibration")
        }

        // 7. Point Color
        var pointColorChanges: [String] = []
        for i in 0..<Int(PC_MAX_POINT_COLORS) {
            let pp = prev.pointColor(at: i)
            let cp = cur.pointColor(at: i)
            guard bytesDiffer(pp, cp) else { continue }
            if pp.enabled == 0 && cp.enabled != 0 {
                pointColorChanges.append("Point Color · Pick")
            } else if pp.enabled != 0 && cp.enabled == 0 {
                pointColorChanges.append("Point Color · Off")
            } else if changed(pp.src_h, cp.src_h) || changed(pp.src_s, cp.src_s, eps: 0.005) || changed(pp.src_l, cp.src_l, eps: 0.005) {
                pointColorChanges.append("Point Color · Pick")
            } else {
                var pcDiffs: [String] = []
                if changed(pp.shift_h, cp.shift_h) { pcDiffs.append(String(format: "Hue %+.0f", cp.shift_h)) }
                if changed(pp.shift_s, cp.shift_s) { pcDiffs.append(String(format: "Sat %+.0f", cp.shift_s)) }
                if changed(pp.shift_l, cp.shift_l) { pcDiffs.append(String(format: "Lum %+.0f", cp.shift_l)) }
                if changed(pp.range, cp.range) { pcDiffs.append(String(format: "Range %.0f", cp.range)) }
                pointColorChanges.append(pcDiffs.count == 1 ? "Point Color · \(pcDiffs[0])" : "Point Color")
            }
        }
        if !pointColorChanges.isEmpty {
            changedTools.append(pointColorChanges.count == 1 ? pointColorChanges[0] : "Point Color")
        }

        // 8. Develop (Exposure, Curves, Sharpen, Noise Reduction, Optics, Transform)
        var devChanges: [String] = []
        if changed(prev.exposure, cur.exposure, eps: 0.005) { devChanges.append(String(format: "Exposure %+.2f", cur.exposure)) }
        if changed(prev.contrast, cur.contrast) { devChanges.append(String(format: "Contrast %+.0f", cur.contrast)) }
        if changed(prev.highlights, cur.highlights) { devChanges.append(String(format: "Highlights %+.0f", cur.highlights)) }
        if changed(prev.shadows, cur.shadows) { devChanges.append(String(format: "Shadows %+.0f", cur.shadows)) }
        if changed(prev.whites, cur.whites) { devChanges.append(String(format: "Whites %+.0f", cur.whites)) }
        if changed(prev.blacks, cur.blacks) { devChanges.append(String(format: "Blacks %+.0f", cur.blacks)) }
        if changed(prev.temperature, cur.temperature) { devChanges.append(String(format: "Temp %+.0f", cur.temperature)) }
        if changed(prev.tint, cur.tint) { devChanges.append(String(format: "Tint %+.0f", cur.tint)) }
        if bytesDiffer(prev.curve_rgb, cur.curve_rgb) || bytesDiffer(prev.curve_r, cur.curve_r) ||
            bytesDiffer(prev.curve_g, cur.curve_g) || bytesDiffer(prev.curve_b, cur.curve_b) {
            devChanges.append("Tone Curve")
        }
        if changed(prev.dev_sharpen, cur.dev_sharpen) || changed(prev.dev_sharpen_radius, cur.dev_sharpen_radius) ||
            changed(prev.dev_sharpen_masking, cur.dev_sharpen_masking) {
            devChanges.append("Sharpness \(Int(cur.dev_sharpen.rounded()))")
        }
        if changed(prev.dev_denoise_luma, cur.dev_denoise_luma) || changed(prev.dev_denoise_color, cur.dev_denoise_color) ||
            changed(prev.dev_denoise_boost, cur.dev_denoise_boost) {
            devChanges.append("Noise Reduction")
        }
        if prev.optics_auto_profile != cur.optics_auto_profile {
            devChanges.append(cur.optics_auto_profile != 0 ? "Lens Profile On" : "Lens Profile Off")
        } else if changed(prev.optics_distortion, cur.optics_distortion) || changed(prev.optics_devignette, cur.optics_devignette) ||
            changed(prev.optics_vignette_midpoint, cur.optics_vignette_midpoint) || changed(prev.optics_ca, cur.optics_ca) ||
            bytesDiffer(prev.optics_profile_name, cur.optics_profile_name) {
            devChanges.append("Optics")
        }
        if changed(prev.transform_vertical, cur.transform_vertical) || changed(prev.transform_horizontal, cur.transform_horizontal) ||
            changed(prev.transform_aspect, cur.transform_aspect) {
            devChanges.append("Transform")
        }
        if !devChanges.isEmpty {
            changedTools.append(devChanges.count == 1 ? devChanges[0] : "Develop")
        }

        // 9. Enhance
        if changed(prev.accent, cur.accent) { changedTools.append(String(format: "Accent AI %.0f", cur.accent)) }
        if changed(prev.sky_enhancer, cur.sky_enhancer) { changedTools.append(String(format: "Sky Enhancer %.0f", cur.sky_enhancer)) }

        // 10. Crop & Geometry
        let cropRectChanged = changed(prev.crop_x, cur.crop_x, eps: 0.002) || changed(prev.crop_y, cur.crop_y, eps: 0.002) ||
            changed(prev.crop_w, cur.crop_w, eps: 0.002) || changed(prev.crop_h, cur.crop_h, eps: 0.002)
        if prev.rotate_steps != cur.rotate_steps {
            changedTools.append("Rotate")
        } else if prev.flip_h != cur.flip_h || prev.flip_v != cur.flip_v {
            changedTools.append("Flip")
        } else if cropRectChanged {
            changedTools.append("Crop")
        } else if changed(prev.straighten, cur.straighten) {
            changedTools.append(String(format: "Straighten %+.1f°", cur.straighten))
        }

        // 11. Structure
        if changed(prev.structure_amount, cur.structure_amount) && !changed(prev.structure_boost, cur.structure_boost) {
            changedTools.append(String(format: "Structure %+.0f", cur.structure_amount))
        } else if changed(prev.structure_amount, cur.structure_amount) || changed(prev.structure_boost, cur.structure_boost) {
            changedTools.append("Structure")
        }

        // 12. Color & HSL
        var colorDiffs: [String] = []
        if changed(prev.saturation, cur.saturation) { colorDiffs.append(String(format: "Saturation %+.0f", cur.saturation)) }
        if changed(prev.vibrance, cur.vibrance) { colorDiffs.append(String(format: "Vibrance %+.0f", cur.vibrance)) }
        if changed(prev.remove_color_cast, cur.remove_color_cast) { colorDiffs.append(String(format: "Color Cast %.0f", cur.remove_color_cast)) }
        if bytesDiffer(prev.hsl_hue, cur.hsl_hue) || bytesDiffer(prev.hsl_sat, cur.hsl_sat) || bytesDiffer(prev.hsl_lum, cur.hsl_lum) {
            colorDiffs.append("HSL")
        }
        if colorDiffs.count == 1 {
            changedTools.append(colorDiffs[0])
        } else if colorDiffs.count > 1 {
            changedTools.append("Color")
        }

        // 13. Black & White
        if prev.bw_enabled != cur.bw_enabled {
            changedTools.append(cur.bw_enabled != 0 ? "B&W On" : "B&W Off")
        } else if bytesDiffer(prev.bw_lum, cur.bw_lum) || bytesDiffer(prev.bw_sat, cur.bw_sat) {
            changedTools.append("B&W Mix")
        }

        // 14. Details
        if changed(prev.details_small, cur.details_small) || changed(prev.details_medium, cur.details_medium) ||
            changed(prev.details_large, cur.details_large) || changed(prev.details_masking, cur.details_masking) ||
            changed(prev.sharpen_amount, cur.sharpen_amount) || changed(prev.sharpen_radius, cur.sharpen_radius) ||
            changed(prev.sharpen_masking, cur.sharpen_masking) {
            changedTools.append("Details")
        }

        // 15. Denoise
        if changed(prev.denoise_luma, cur.denoise_luma) || changed(prev.denoise_color, cur.denoise_color) ||
            changed(prev.denoise_boost, cur.denoise_boost) {
            changedTools.append("Denoise")
        }

        // 16. Landscape
        if changed(prev.dehaze, cur.dehaze) && !changed(prev.golden_hour, cur.golden_hour) &&
            !changed(prev.foliage_enhancer, cur.foliage_enhancer) && !changed(prev.foliage_hue, cur.foliage_hue) {
            changedTools.append(String(format: "Dehaze %.0f", cur.dehaze))
        } else if changed(prev.golden_hour, cur.golden_hour) && !changed(prev.dehaze, cur.dehaze) &&
            !changed(prev.foliage_enhancer, cur.foliage_enhancer) && !changed(prev.foliage_hue, cur.foliage_hue) {
            changedTools.append(String(format: "Golden Hour %.0f", cur.golden_hour))
        } else if changed(prev.dehaze, cur.dehaze) || changed(prev.golden_hour, cur.golden_hour) ||
            changed(prev.foliage_enhancer, cur.foliage_enhancer) || changed(prev.foliage_hue, cur.foliage_hue) {
            changedTools.append("Landscape")
        }

        // 17. Vignette
        if changed(prev.vignette_amount, cur.vignette_amount) &&
            !changed(prev.vignette_size, cur.vignette_size) && !changed(prev.vignette_roundness, cur.vignette_roundness) &&
            !changed(prev.vignette_feather, cur.vignette_feather) && !changed(prev.vignette_inner_light, cur.vignette_inner_light) &&
            !changed(prev.vignette_center_x, cur.vignette_center_x, eps: 0.002) && !changed(prev.vignette_center_y, cur.vignette_center_y, eps: 0.002) {
            changedTools.append(String(format: "Vignette %+.0f", cur.vignette_amount))
        } else if changed(prev.vignette_amount, cur.vignette_amount) || changed(prev.vignette_size, cur.vignette_size) ||
            changed(prev.vignette_roundness, cur.vignette_roundness) || changed(prev.vignette_feather, cur.vignette_feather) ||
            changed(prev.vignette_inner_light, cur.vignette_inner_light) ||
            changed(prev.vignette_center_x, cur.vignette_center_x, eps: 0.002) || changed(prev.vignette_center_y, cur.vignette_center_y, eps: 0.002) {
            changedTools.append("Vignette")
        }

        // 18. Sunrays
        if changed(prev.sun_amount, cur.sun_amount) || changed(prev.sun_look, cur.sun_look) ||
            changed(prev.sun_length, cur.sun_length) || changed(prev.sun_penetration, cur.sun_penetration) ||
            changed(prev.sun_radius, cur.sun_radius) || changed(prev.sun_glow_radius, cur.sun_glow_radius) ||
            changed(prev.sun_glow_amount, cur.sun_glow_amount) || changed(prev.sun_rays_number, cur.sun_rays_number) ||
            changed(prev.sun_randomize, cur.sun_randomize) || changed(prev.sun_warmth, cur.sun_warmth) ||
            changed(prev.sun_rays_warmth, cur.sun_rays_warmth) ||
            changed(prev.sun_center_x, cur.sun_center_x, eps: 0.002) || changed(prev.sun_center_y, cur.sun_center_y, eps: 0.002) {
            changedTools.append("Sunrays")
        }

        // 19. Dramatic
        if changed(prev.dramatic_amount, cur.dramatic_amount) || changed(prev.dramatic_local_contrast, cur.dramatic_local_contrast) ||
            changed(prev.dramatic_brightness, cur.dramatic_brightness) || changed(prev.dramatic_saturation, cur.dramatic_saturation) {
            changedTools.append("Dramatic")
        }

        // 20. Mood / 3D LUT
        let lutChanged = prev.lut_builtin_id != cur.lut_builtin_id || cString(prev.lut_path) != cString(cur.lut_path)
        if lutChanged || changed(prev.lut_amount, cur.lut_amount) ||
            changed(prev.lut_contrast, cur.lut_contrast) || changed(prev.lut_saturation, cur.lut_saturation) {
            if cur.lut_builtin_id > 0, let name = pc_lut_builtin_name(cur.lut_builtin_id) {
                changedTools.append(String(cString: name))
            } else {
                changedTools.append("Mood")
            }
        }

        // 21. Split Toning
        if changed(prev.toning_amount, cur.toning_amount) || changed(prev.toning_highlights_hue, cur.toning_highlights_hue) ||
            changed(prev.toning_highlights_sat, cur.toning_highlights_sat) || changed(prev.toning_shadows_hue, cur.toning_shadows_hue) ||
            changed(prev.toning_shadows_sat, cur.toning_shadows_sat) || changed(prev.toning_balance, cur.toning_balance) {
            changedTools.append("Toning")
        }

        // 22. Matte
        if changed(prev.matte_amount, cur.matte_amount) &&
            !changed(prev.matte_fade, cur.matte_fade) && !changed(prev.matte_contrast, cur.matte_contrast) &&
            !changed(prev.matte_vividness, cur.matte_vividness) && !changed(prev.matte_tone_range, cur.matte_tone_range) &&
            !changed(prev.matte_tone_hue, cur.matte_tone_hue) && !changed(prev.matte_tone_sat, cur.matte_tone_sat) {
            changedTools.append(String(format: "Matte %.0f", cur.matte_amount))
        } else if changed(prev.matte_amount, cur.matte_amount) || changed(prev.matte_fade, cur.matte_fade) ||
            changed(prev.matte_contrast, cur.matte_contrast) || changed(prev.matte_vividness, cur.matte_vividness) ||
            changed(prev.matte_tone_range, cur.matte_tone_range) || changed(prev.matte_tone_hue, cur.matte_tone_hue) ||
            changed(prev.matte_tone_sat, cur.matte_tone_sat) {
            changedTools.append("Matte")
        }

        // 23. Glow
        if changed(prev.glow_amount, cur.glow_amount) &&
            prev.glow_type == cur.glow_type && !changed(prev.glow_softness, cur.glow_softness) &&
            !changed(prev.glow_brightness, cur.glow_brightness) && !changed(prev.glow_contrast, cur.glow_contrast) &&
            !changed(prev.glow_warmth, cur.glow_warmth) {
            changedTools.append(String(format: "Glow %.0f", cur.glow_amount))
        } else if prev.glow_type != cur.glow_type || changed(prev.glow_amount, cur.glow_amount) ||
            changed(prev.glow_softness, cur.glow_softness) || changed(prev.glow_brightness, cur.glow_brightness) ||
            changed(prev.glow_contrast, cur.glow_contrast) || changed(prev.glow_warmth, cur.glow_warmth) {
            changedTools.append("Glow")
        }

        // 24. Grain
        if changed(prev.grain_amount, cur.grain_amount) &&
            !changed(prev.grain_size, cur.grain_size) && !changed(prev.grain_roughness, cur.grain_roughness) {
            changedTools.append(String(format: "Grain %.0f", cur.grain_amount))
        } else if changed(prev.grain_amount, cur.grain_amount) || changed(prev.grain_size, cur.grain_size) ||
            changed(prev.grain_roughness, cur.grain_roughness) {
            changedTools.append("Grain")
        }

        // 25. Atmosphere
        if prev.atmosphere_mode != cur.atmosphere_mode || changed(prev.atmosphere_amount, cur.atmosphere_amount) ||
            changed(prev.atmosphere_depth, cur.atmosphere_depth) || changed(prev.atmosphere_lightness, cur.atmosphere_lightness) {
            changedTools.append("Atmosphere")
        }

        // 26. High Key
        if changed(prev.highkey_amount, cur.highkey_amount) || changed(prev.highkey_standard, cur.highkey_standard) ||
            changed(prev.highkey_dynamic, cur.highkey_dynamic) || changed(prev.highkey_blacks, cur.highkey_blacks) ||
            changed(prev.highkey_glow, cur.highkey_glow) || changed(prev.highkey_saturation, cur.highkey_saturation) ||
            changed(prev.highkey_contrast, cur.highkey_contrast) {
            changedTools.append("High Key")
        }

        // 27. Relight
        if changed(prev.relight_near, cur.relight_near) || changed(prev.relight_far, cur.relight_far) ||
            changed(prev.relight_depth, cur.relight_depth) || changed(prev.relight_dehalo, cur.relight_dehalo) ||
            changed(prev.relight_warmth_near, cur.relight_warmth_near) || changed(prev.relight_warmth_far, cur.relight_warmth_far) {
            changedTools.append("Relight")
        }

        // 28. Supercontrast
        if changed(prev.sc_highlights, cur.sc_highlights) || changed(prev.sc_highlights_balance, cur.sc_highlights_balance) ||
            changed(prev.sc_midtones, cur.sc_midtones) || changed(prev.sc_midtones_balance, cur.sc_midtones_balance) ||
            changed(prev.sc_shadows, cur.sc_shadows) || changed(prev.sc_shadows_balance, cur.sc_shadows_balance) {
            changedTools.append("Supercontrast")
        }

        // 29. Color Harmony
        if changed(prev.ch_brilliance, cur.ch_brilliance) || changed(prev.ch_warmth, cur.ch_warmth) ||
            changed(prev.ch_contrast_amount, cur.ch_contrast_amount) || changed(prev.ch_contrast_hue, cur.ch_contrast_hue) ||
            changed(prev.ch_split_warm, cur.ch_split_warm) || changed(prev.ch_split_cool, cur.ch_split_cool) ||
            bytesDiffer(prev.ch_bal_sh, cur.ch_bal_sh) || bytesDiffer(prev.ch_bal_mid, cur.ch_bal_mid) ||
            bytesDiffer(prev.ch_bal_hi, cur.ch_bal_hi) {
            changedTools.append("Color Harmony")
        }

        // 30. Dodge & Burn
        if prev.dodge_burn_count != cur.dodge_burn_count || changed(prev.dodge_burn_amount, cur.dodge_burn_amount) ||
            bytesDiffer(prev.dodge_burn_strokes, cur.dodge_burn_strokes) {
            changedTools.append("Dodge & Burn")
        }

        // 31. AI Retouch
        if prev.rsfnet_style != cur.rsfnet_style || changed(prev.rsfnet_amount, cur.rsfnet_amount, eps: 0.5) {
            if let st = RSFNetStyle(rawValue: cur.rsfnet_style), cur.rsfnet_amount > 0.01 {
                if prev.rsfnet_style == cur.rsfnet_style {
                    changedTools.append("\(st.title) \(Int(cur.rsfnet_amount.rounded()))%")
                } else {
                    changedTools.append(st.title)
                }
            } else {
                changedTools.append("AI Retouch Off")
            }
        }

        // 32. Preset Amount
        if changedTools.isEmpty && changed(prev.preset_amount, cur.preset_amount, eps: 0.005) {
            changedTools.append("Preset \(Int((cur.preset_amount * 100).rounded()))%")
        }

        // 33. Tool Visibility Toggle Fallback
        if changedTools.isEmpty && prev.enabled_tools != cur.enabled_tools {
            let diff = prev.enabled_tools ^ cur.enabled_tools
            var bits: [UInt32] = []
            for shift in 0..<32 {
                let bit = UInt32(1) << shift
                if (diff & bit) != 0 { bits.append(bit) }
            }
            if bits.count == 1 {
                let bit = bits[0]
                let verb = (cur.enabled_tools & bit) != 0 ? "Enable" : "Disable"
                changedTools.append("\(verb) \(toolDisplayName(for: bit))")
            } else {
                changedTools.append("Toggle Tools")
            }
        }

        if cur.isIdentity && !prev.isIdentity {
            if changedTools.count == 1 && changedTools[0] == "Remove Mask" {
                return "Remove Mask"
            }
            return "Reset"
        }

        if changedTools.isEmpty { return "Adjust" }
        if changedTools.count == 1 { return changedTools[0] }
        if changedTools.count == 2 { return "\(changedTools[0]), \(changedTools[1])" }
        return "\(changedTools[0]), \(changedTools[1]) +\(changedTools.count - 2)"
    }

    func copyAdjustments(fromPhotoID explicitID: Int64? = nil) {
        guard let sourceID = explicitID ?? activePhotoID ?? selectedPhotoIDs.first else {
            clipboardParams = editParams
            clipboardPresetID = activePresetID
            clipboardPresetAmount = presetAmount
            PCHaptics.alignment()
            flashTriageToast(icon: "doc.on.doc", text: "Style Copied", colorName: "warm")
            flashStatus("Style copied")
            return
        }
        let activeReady = (sourceID == activePhotoID)
            && (lastPersisted?.0 == sourceID || userModifiedDuringLoad || activeLoadTask == nil)
        if activeReady {
            clipboardParams = editParams
            clipboardPresetID = activePresetID
            clipboardPresetAmount = presetAmount
            PCHaptics.alignment()
            flashTriageToast(icon: "doc.on.doc", text: "Style Copied", colorName: "warm")
            flashStatus("Style copied")
            return
        }
        let catalogRef = catalog
        Task { [weak self] in
            let (savedParams, savedPresetID, savedAmt) = await catalogRef.loadEdits(photoID: sourceID)
            guard let self else { return }
            self.clipboardParams = savedParams
            self.clipboardPresetID = savedPresetID
            self.clipboardPresetAmount = savedAmt
            PCHaptics.alignment()
            self.flashTriageToast(icon: "doc.on.doc", text: "Style Copied", colorName: "warm")
            self.flashStatus("Style copied")
        }
    }

    func pasteAdjustments(
        toSelectedInCatalog: Bool = true,
        explicitTargets: Set<Int64>? = nil,
        mask: EditSyncMask = .defaultPaste
    ) {
        guard let clip = clipboardParams else { return }
        let targets: Set<Int64>
        if let explicitTargets, !explicitTargets.isEmpty {
            targets = explicitTargets
        } else if (toSelectedInCatalog || selectedPhotoIDs.count > 1) && !selectedPhotoIDs.isEmpty {
            targets = selectedPhotoIDs
        } else if let aid = activePhotoID {
            targets = [aid]
        } else {
            return
        }

        let clipPresetID = clipboardPresetID
        let clipPresetAmt = clipboardPresetAmount
        let others = targets.subtracting(activePhotoID.map { [$0] } ?? [])
        if let aid = activePhotoID, targets.contains(aid) {
            userModifiedDuringLoad = true
            editParams = editParams.applying(from: clip, mask: mask, photoSize: photoSize)
            activePresetID = clipPresetID
            presetAmount = clipPresetAmt
            activePresetBase = presets.first(where: { $0.id == clipPresetID })?.params
            armFilterWash(direction: 1.0)
            scheduleRender()
            commitUndoSnapshot(syncSelection: false)
        }
        if !others.isEmpty {
            let sizes = photoSizes(of: others)
            applyBatch(to: Array(others), recordStep: others.count < targets.count) { id, existing, _ in
                (existing.applying(from: clip, mask: mask, photoSize: sizes[id] ?? PhotoSize(3, 2)), (clipPresetID, clipPresetAmt))
            }
        }
        PCHaptics.alignment()
        flashTriageToast(
            icon: "doc.on.clipboard",
            text: targets.count > 1 ? "Style Pasted (\(targets.count))" : "Style Pasted",
            colorName: "warm"
        )
        flashStatus("Applied style to \(targets.count) photo(s)")
    }

    private func photoSizes(of ids: Set<Int64>) -> [Int64: PhotoSize] {
        Dictionary(photos.filter { ids.contains($0.id) }.map { ($0.id, $0.uncroppedSize) }, uniquingKeysWith: { a, _ in a })
    }

    func openSyncSheet() {
        let detected = editParams.modifiedGroups()
        var pre = detected
        pre.cropAndTransform = false
        pre.dodgeAndBurn = false
        syncMask = pre.anySelected ? pre : .defaultPaste
        syncMatchExposure = false
        showSyncSheet = true
    }

    func syncTargetPhotos(_ target: SyncTarget) -> [PhotoItem] {
        let aid = activePhotoID
        switch target {
        case .selected:
            return photos.filter { selectedPhotoIDs.contains($0.id) && $0.id != aid }
        case .picks:
            return photos.filter { $0.flag == 1 && $0.id != aid }
        case .currentView:
            return photos.filter { $0.id != aid }
        }
    }

    func syncAdjustments(target: SyncTarget, mask: EditSyncMask, matchExposure: Bool) {
        guard activePhotoID != nil, mask.anySelected || matchExposure else { return }
        let targetItems = syncTargetPhotos(target)
        guard !targetItems.isEmpty else {
            flashStatus("No target photos to sync")
            return
        }
        flushSave()
        let sourceParams = editParams
        let sourceLuma = max(0.05, sceneAnalysis?.meanLuma ?? 0.42)
        let catalogRef = catalog
        let cachedMap = previewCache.mapValues { $0.scene.meanLuma }
        isSyncingEdits = true

        Task.detached(priority: .userInitiated) { [weak self] in
            var syncedCount = 0
            for item in targetItems {
                let (existing, _, _) = await catalogRef.loadEdits(photoID: item.id)
                var merged = existing.applying(from: sourceParams, mask: mask, photoSize: item.uncroppedSize)
                if matchExposure {
                    let targetLuma: Float?
                    if let cached = cachedMap[item.id] {
                        targetLuma = cached
                    } else if let preview = ManagedImage.loadFastPreview(path: item.path, maxDim: 420) {
                        targetLuma = preview.analyzeScene().meanLuma
                    } else {
                        targetLuma = nil
                    }
                    if let tl = targetLuma, tl > 0.01 {
                        let evDelta = Float(max(-2.0, min(2.0, log2(Double(sourceLuma) / Double(max(0.05, tl))) * 0.85)))
                        merged.exposure = max(-5.0, min(5.0, sourceParams.exposure + evDelta))
                        merged.enabled_tools |= UInt32(PC_TOOL_DEVELOP)
                    }
                }
                catalogRef.saveEdits(photoID: item.id, params: merged, presetID: 0, presetAmount: 1.0)
                await self?.recordExternalEdit(item.id, before: existing, after: merged)
                syncedCount += 1
            }
            let finalCount = syncedCount
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isSyncingEdits = false
                self.showSyncSheet = false
                Task { await self.refreshCatalog() }
                if self.isCompareMode {
                    self.refreshCompareCandidateRender()
                }
                let msg = matchExposure && !mask.anySelected
                    ? "Matched exposure on \(finalCount) photo(s)"
                    : "Synced edits to \(finalCount) photo(s)"
                self.flashStatus(msg)
            }
        }
    }

    func matchExposureAcrossBatch() {
        guard activePhotoID != nil else { return }
        let target: SyncTarget = selectedPhotoIDs.count > 1 ? .selected : .picks
        syncAdjustments(target: target, mask: .none, matchExposure: true)
    }

    func resetAllEdits() {
        PCHaptics.alignment()
        endHoverPreview()
        hoverPreviewCache.removeAll()
        userModifiedDuringLoad = true
        editParams = .makeDefault()
        activePresetID = 0
        activeAIStyleID = nil
        activeAIFiveK = false
        activePresetBase = nil
        presetAmount = 1.0
        armFilterWash(direction: -1.0)
        scheduleRender(interactive: false)
        commitUndoSnapshot()
    }

    private func scheduleSave() {
        saveWorkItem?.cancel()
        guard let id = activePhotoID else { return }
        if let earlier = pendingSave, earlier.id != id { persist(earlier) }
        pendingSave = PendingSave(id: id, params: editParams, presetID: activePresetID, presetAmount: presetAmount)
        let item = DispatchWorkItem { [weak self] in
            guard let self, let save = self.pendingSave else { return }
            self.persist(save)
            self.updateEditedThumbnails()
        }
        saveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
    }

    private func persist(_ save: PendingSave) {
        pendingSave = nil
        lastPersisted = (save.id, save.params)
        catalog.saveEdits(photoID: save.id, params: save.params, presetID: save.presetID, presetAmount: save.presetAmount)
        if let idx = photos.firstIndex(where: { $0.id == save.id }) {
            photos[idx].isEdited = !save.params.isIdentity
        }
    }

    private func flushSave() {
        saveWorkItem?.cancel()
        if let save = pendingSave {
            persist(save)
            updateEditedThumbnails()
        } else if let id = activePhotoID, proxyPhotoID == id, let last = lastPersisted, last.id == id,
                  !paramsRoughlyEqual(last.params, editParams) {
            persist(PendingSave(id: id, params: editParams, presetID: activePresetID, presetAmount: presetAmount))
            updateEditedThumbnails()
        }
    }

    /// Writes the last edit to disk before returning (used on quit)
    func flushPendingEdits() {
        flushSave()
        catalog.waitForPendingWrites()
    }

    private func paramsRoughlyEqual(_ a: pc_edit_params_t, _ b: pc_edit_params_t) -> Bool {
        var x = a, y = b
        return memcmp(&x, &y, MemoryLayout<pc_edit_params_t>.size) == 0
    }

    // MARK: - Presets & Live Previews

    func recomputeRecommendations() {
        guard let scene = sceneAnalysis, !presets.isEmpty else {
            recommendedPresetIDs = []
            return
        }
        var rawScene = scene.raw
        if knownToShowPeople == true {
            rawScene.is_portrait_like = 1
            rawScene.is_landscape_like = 0
        }
        let recs = presets.map { p -> pc_preset_record_t in
            var r = pc_preset_record_t()
            r.id = p.id
            writeCString(p.name, to: &r.name)
            writeCString(p.category, to: &r.category)
            writeCString(p.tags, to: &r.tags)
            r.is_favorite = p.isFavorite ? 1 : 0
            return r
        }
        var ids = Array(repeating: Int64(0), count: 8)
        let n = recs.withUnsafeBufferPointer { buf in
            pc_recommend_presets(&rawScene, buf.baseAddress, Int32(buf.count), &ids, 8)
        }
        recommendedPresetIDs = Array(ids.prefix(max(0, Int(n))))
    }

    func generateRSFNetPreviewsIfNeeded() {
        guard hasRSFNet, let thumb = presetProxy, let photoID = activePhotoID, proxyPhotoID == photoID else { return }
        let gen = previewGeneration
        let available = availablePrimaryRetouchStyles + availableComparisonRetouchStyles
        let stylesNeeded = available.filter { thumbStore.rsfnetPreviews[$0.rawValue] == nil || rsfnetFittedCache[$0.rawValue] == nil }
        guard !stylesNeeded.isEmpty, rsfnetPreviewRequestedGen != gen else { return }
        rsfnetPreviewRequestedGen = gen
        rsfnetPreviewTask?.cancel()

        rsfnetPreviewTask = Task.detached(priority: .utility) { [weak self] in
            let srgbThumb = thumb.isLinear
                ? (thumb.process(params: .makeDefault(), applyCrop: false) ?? thumb)
                : thumb
            for style in stylesNeeded {
                if Task.isCancelled { return }
                var p = pc_edit_params_t.makeDefault()
                p.rsfnet_style = style.rawValue
                p.rsfnet_amount = 100
                p.enabled_tools |= UInt32(PC_TOOL_AI_RETOUCH)
                let cg = withUnsafePointer(to: &p) { srgbThumb.process(paramsPtr: $0, applyCrop: false) }?.toCGImage()
                let fitted = AIEngine.estimateRetouchSliders(image: srgbThumb, style: style.rawValue)
                if Task.isCancelled { return }
                await MainActor.run { [weak self] in
                    guard let self, self.previewGeneration == gen, self.activePhotoID == photoID else { return }
                    if let cg {
                        self.thumbStore.rsfnetPreviews[style.rawValue] = cg
                    }
                    if let fitted {
                        self.rsfnetFittedCache[style.rawValue] = fitted
                    }
                }
            }
        }
    }

    func generatePresetPreviewsIfNeeded() {
        generateRSFNetPreviewsIfNeeded()
        guard let thumb = presetProxy, let photoID = activePhotoID, proxyPhotoID == photoID else { return }
        let gen = previewGeneration
        let recSet = Set(recommendedPresetIDs)
        let needed = presets
            .filter { thumbStore.presetPreviews[$0.id] == nil }
            .sorted { a, b in
                let ra = recSet.contains(a.id)
                let rb = recSet.contains(b.id)
                if ra != rb { return ra }
                return a.id < b.id
            }
        guard !needed.isEmpty else { return }
        presetPreviewTask?.cancel()

        presetPreviewTask = Task.detached(priority: .utility) { [weak self] in
            let maxConcurrent = 2
            var nextIdx = 0
            var batch: [Int64: CGImage] = [:]
            batch.reserveCapacity(needed.count)

            await withTaskGroup(of: (Int64, CGImage)?.self) { group in
                func enqueueNext() {
                    guard !Task.isCancelled, nextIdx < needed.count else { return }
                    let preset = needed[nextIdx]
                    nextIdx += 1
                    group.addTask {
                        guard !Task.isCancelled,
                              let cg = withUnsafePointer(to: preset.params, {
                                  thumb.process(paramsPtr: $0, applyCrop: false)
                              })?.toCGImage() else {
                            return nil
                        }
                        return (preset.id, cg)
                    }
                }
                for _ in 0..<min(maxConcurrent, needed.count) {
                    enqueueNext()
                }
                for await pair in group {
                    if Task.isCancelled {
                        group.cancelAll()
                        return
                    }
                    if let (id, cg) = pair {
                        batch[id] = cg
                    }
                    enqueueNext()
                }
            }

            guard !Task.isCancelled else { return }
            let finalBatch = batch
            await MainActor.run { [weak self] in
                guard let self, self.previewGeneration == gen, self.activePhotoID == photoID else { return }
                self.thumbStore.presetPreviews.merge(finalBatch) { _, b in b }
            }
        }
    }

    nonisolated static func applyFittedSliders(_ fitted: pc_edit_params_t, into p: inout pc_edit_params_t) {
        p.exposure = fitted.exposure
        p.contrast = fitted.contrast
        p.highlights = fitted.highlights
        p.shadows = fitted.shadows
        p.whites = fitted.whites
        p.blacks = fitted.blacks
        p.temperature = fitted.temperature
        p.tint = fitted.tint
        p.saturation = fitted.saturation
        p.vibrance = fitted.vibrance
        p.ai_base = (
            fitted.exposure, fitted.contrast, fitted.highlights, fitted.shadows, fitted.whites,
            fitted.blacks, fitted.temperature, fitted.tint, fitted.saturation, fitted.vibrance
        )
        if (fitted.enabled_tools & UInt32(PC_TOOL_DEVELOP)) != 0 {
            p.enabled_tools |= UInt32(PC_TOOL_DEVELOP)
        }
        if (fitted.enabled_tools & UInt32(PC_TOOL_COLOR)) != 0 {
            p.enabled_tools |= UInt32(PC_TOOL_COLOR)
        }
        p.ai_sliders_applied = 1
    }

    func beginHoverPreview(rsfStyle style: RSFNetStyle) {
        hoverExitTask?.cancel()
        hoverExitTask = nil
        guard activePhoto != nil, hasRSFNet, let proxy = interactiveProxy ?? workingProxy else { return }
        let key = "rsf:\(style.rawValue)"

        if editParams.rsfnet_style == style.rawValue {
            hoverPreviewTask?.cancel()
            hoverPreviewTask = nil
            hoverPreviewKey = key
            hoverPreviewImage = nil
            return
        }
        if let cached = hoverPreviewCache[key] {
            hoverPreviewTask?.cancel()
            hoverPreviewTask = nil
            hoverPreviewKey = key
            hoverPreviewImage = cached
            return
        }

        hoverPreviewKey = key
        hoverPreviewTask?.cancel()

        let gen = previewGeneration
        let photoID = proxyPhotoID
        let applyCrop = !isCropToolExpanded
        let clipping = showClippingOverlay
        let focusMask = showFocusMask
        let amt: Float = editParams.rsfnet_amount > 0.5 ? editParams.rsfnet_amount : 100
        let baseParams = editParams
        let cachedFitted = rsfnetFittedCache[style.rawValue]
        let fitSrc = presetProxy ?? proxy

        hoverPreviewTask = Task.detached(priority: .userInitiated) { [weak self] in
            try? await Task.sleep(for: .milliseconds(25))
            guard !Task.isCancelled else { return }
            let fitted = cachedFitted ?? AIEngine.estimateRetouchSliders(image: fitSrc, style: style.rawValue)
            guard !Task.isCancelled else { return }
            var p = baseParams
            if let fitted {
                Self.applyFittedSliders(fitted, into: &p)
            }
            p.rsfnet_style = style.rawValue
            p.rsfnet_amount = amt
            p.enabled_tools |= UInt32(PC_TOOL_AI_RETOUCH)
            let cg = proxy.process(params: p, applyCrop: applyCrop)?.toCGImage(showClipping: clipping, showFocusMask: focusMask)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self,
                      self.previewGeneration == gen,
                      self.proxyPhotoID == photoID,
                      self.hoverPreviewKey == key else { return }
                if let fitted {
                    self.rsfnetFittedCache[style.rawValue] = fitted
                }
                if let cg {
                    self.hoverPreviewCache[key] = cg
                    self.hoverPreviewImage = cg
                }
            }
        }
    }

    func beginHoverPreview(preset: PresetItem) {
        hoverExitTask?.cancel()
        hoverExitTask = nil
        guard activePhoto != nil, let proxy = interactiveProxy ?? workingProxy else { return }
        let key = "preset:\(preset.id)"

        if activePresetID == preset.id && abs(presetAmount - 1.0) < 0.01 {
            hoverPreviewTask?.cancel()
            hoverPreviewTask = nil
            hoverPreviewKey = key
            hoverPreviewImage = nil
            return
        }
        if let cached = hoverPreviewCache[key] {
            hoverPreviewTask?.cancel()
            hoverPreviewTask = nil
            hoverPreviewKey = key
            hoverPreviewImage = cached
            return
        }

        hoverPreviewKey = key
        hoverPreviewTask?.cancel()

        let previewParams = neutralPreservingGeometry().blended(with: preset.params, amount: 1.0)
        let gen = previewGeneration
        let photoID = proxyPhotoID
        let applyCrop = !isCropToolExpanded
        let clipping = showClippingOverlay
        let focusMask = showFocusMask

        hoverPreviewTask = Task.detached(priority: .userInitiated) { [weak self] in
            try? await Task.sleep(for: .milliseconds(25))
            guard !Task.isCancelled else { return }
            let cg = proxy.process(params: previewParams, applyCrop: applyCrop)?.toCGImage(showClipping: clipping, showFocusMask: focusMask)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self,
                      self.previewGeneration == gen,
                      self.proxyPhotoID == photoID,
                      self.hoverPreviewKey == key else { return }
                if let cg {
                    self.hoverPreviewCache[key] = cg
                    self.hoverPreviewImage = cg
                }
            }
        }
    }

    func endHoverPreview(matchingKey key: String? = nil, immediate: Bool = false) {
        if let key, hoverPreviewKey != key { return }
        if key == nil || immediate {
            hoverExitTask?.cancel()
            hoverExitTask = nil
            hoverPreviewTask?.cancel()
            hoverPreviewTask = nil
            if hoverPreviewKey != nil { hoverPreviewKey = nil }
            if hoverPreviewImage != nil { hoverPreviewImage = nil }
            return
        }
        guard let key else { return }
        hoverExitTask?.cancel()
        hoverExitTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled, let self, self.hoverPreviewKey == key else { return }
            self.hoverPreviewTask?.cancel()
            self.hoverPreviewTask = nil
            self.hoverPreviewKey = nil
            self.hoverPreviewImage = nil
        }
    }

    /// Picks the people or scenery look: catalog analysis first, then a quick face check on the open photo.
    private func applySceneMatchedRetouch() {
        if let people = knownToShowPeople {
            if let style = RSFNetStyle.automatic(forPeople: people) { applyRSFNet(style) }
            return
        }
        guard let cg = originalImage else {
            if let style = RSFNetStyle.automatic(forPeople: false) { applyRSFNet(style) }
            return
        }
        let photoID = activePhotoID
        Task.detached(priority: .userInitiated) { [weak self] in
            let request = VNDetectFaceRectanglesRequest()
            try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([request])
            let hasFace = !(request.results ?? []).isEmpty
            await MainActor.run { [weak self] in
                guard let self, self.activePhotoID == photoID,
                      let style = RSFNetStyle.automatic(forPeople: hasFace) else { return }
                self.applyRSFNet(style)
            }
        }
    }

    /// nil when the photo has not been analyzed yet.
    private var knownToShowPeople: Bool? {
        if let report = portraitReport, !report.faces.isEmpty { return true }
        guard let photo = activePhoto, !photo.aiCategory.isEmpty else { return nil }
        return photo.aiFaceCount > 0 || photo.aiCategory == "Portrait" || photo.aiCategory == "People"
    }

    func applyRSFNet(_ style: RSFNetStyle?, amount: Float = 100) {
        PCHaptics.tap()
        userModifiedDuringLoad = true
        let clampedAmt = min(max(amount, 0), 100)

        guard let style else {
            endHoverPreview()
            hoverPreviewCache.removeAll()
            vlmTask?.cancel()
            vlmTask = nil
            isRunningVLM = false
            vlmStatusText = ""
            vlmResult = nil
            armFilterWash(direction: -1.0)
            if let prev = preAIRetouchParams {
                var restored = prev
                restored.rsfnet_style = Int32(PC_RSFNET_NONE)
                restored.rsfnet_amount = 100
                restored.ai_sliders_applied = 0
                restored.ai_base = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
                preAIRetouchParams = nil
                updateParams({ $0 = restored }, commit: true, syncSelection: false)
            } else {
                updateParams({ p in
                    if p.ai_sliders_applied != 0 {
                        p.exposure = 0
                        p.contrast = 0
                        p.highlights = 0
                        p.shadows = 0
                        p.whites = 0
                        p.blacks = 0
                        p.temperature = 0
                        p.tint = 0
                        p.saturation = 0
                        p.vibrance = 0
                    }
                    p.rsfnet_style = Int32(PC_RSFNET_NONE)
                    p.rsfnet_amount = 100
                    p.ai_sliders_applied = 0
                    p.ai_base = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
                }, commit: true, syncSelection: false)
            }
            if selectedPhotoIDs.count > 1 {
                propagateRSFNetToOtherSelected(style: nil, amount: 100)
                flashTriageToast(icon: "wand.and.stars", text: "AI Retouch Off · \(selectedPhotoIDs.count) photos", colorName: "warm")
            }
            return
        }

        let wasHovered = (hoverPreviewKey == "rsf:\(style.rawValue)" && hoverPreviewImage != nil)
        if wasHovered, let hp = hoverPreviewImage {
            renderedImage = hp
        }
        endHoverPreview()
        hoverPreviewCache.removeAll()

        if preAIRetouchParams == nil && editParams.rsfnet_style == 0 {
            preAIRetouchParams = editParams
        }

        if let fitted = rsfnetFittedCache[style.rawValue] {
            if !wasHovered { armFilterWash(direction: 1.0) }
            updateParams({ p in
                Self.applyFittedSliders(fitted, into: &p)
                p.rsfnet_style = style.rawValue
                p.rsfnet_amount = clampedAmt
                p.enabled_tools |= UInt32(PC_TOOL_AI_RETOUCH)
            }, commit: true, syncSelection: false)
            if selectedPhotoIDs.count > 1 {
                propagateRSFNetToOtherSelected(style: style, amount: clampedAmt)
                flashTriageToast(icon: "wand.and.stars", text: "\(style.title) · \(selectedPhotoIDs.count) photos", colorName: "warm")
            } else {
                flashTriageToast(icon: "wand.and.stars", text: style.title, colorName: "warm")
            }
            return
        }

        guard let src = presetProxy ?? workingProxy else {
            if !wasHovered { armFilterWash(direction: 1.0) }
            updateParams({ p in
                p.rsfnet_style = style.rawValue
                p.rsfnet_amount = clampedAmt
                p.enabled_tools |= UInt32(PC_TOOL_AI_RETOUCH)
            }, commit: true, syncSelection: false)
            if selectedPhotoIDs.count > 1 {
                propagateRSFNetToOtherSelected(style: style, amount: clampedAmt)
                flashTriageToast(icon: "wand.and.stars", text: "\(style.title) · \(selectedPhotoIDs.count) photos", colorName: "warm")
            }
            return
        }

        let gen = previewGeneration
        Task.detached(priority: .userInitiated) { [weak self] in
            let fitted = AIEngine.estimateRetouchSliders(image: src, style: style.rawValue)
            await MainActor.run { [weak self] in
                guard let self, self.previewGeneration == gen else { return }
                if let fitted {
                    self.rsfnetFittedCache[style.rawValue] = fitted
                }
                if !wasHovered { self.armFilterWash(direction: 1.0) }
                self.updateParams({ p in
                    if let fitted {
                        Self.applyFittedSliders(fitted, into: &p)
                    }
                    p.rsfnet_style = style.rawValue
                    p.rsfnet_amount = clampedAmt
                    p.enabled_tools |= UInt32(PC_TOOL_AI_RETOUCH)
                }, commit: true, syncSelection: false)
                if self.selectedPhotoIDs.count > 1 {
                    self.propagateRSFNetToOtherSelected(style: style, amount: clampedAmt)
                    self.flashTriageToast(icon: "wand.and.stars", text: "\(style.title) · \(self.selectedPhotoIDs.count) photos", colorName: "warm")
                } else {
                    self.flashTriageToast(icon: "wand.and.stars", text: style.title, colorName: "warm")
                }
            }
        }
    }

    private func propagateRSFNetToOtherSelected(style: RSFNetStyle?, amount: Float) {
        let others = selectedPhotoIDs.subtracting(activePhotoID.map { [$0] } ?? [])
        guard !others.isEmpty else { return }
        applyRSFNetToPhotos(style, amount: amount, photoIDs: others, includeActive: false)
    }

    func applyRSFNetToPhotos(_ style: RSFNetStyle?, amount: Float = 100, photoIDs: Set<Int64>, includeActive: Bool = true) {
        let clampedAmt = min(max(amount, 0), 100)
        var others = photoIDs
        if includeActive, let aid = activePhotoID, photoIDs.contains(aid) {
            others.remove(aid)
            let saved = selectedPhotoIDs
            selectedPhotoIDs = [aid]
            applyRSFNet(style, amount: clampedAmt)
            selectedPhotoIDs = saved
            flushSave()
        }
        guard !others.isEmpty else { return }
        let styleValue = style?.rawValue
        let message = "Applied '\(style?.title ?? "AI Retouch Off")' to \(photoIDs.count) photo(s)"
        // Called for the rest of a selection when the open photo has just changed the same way
        applyBatch(to: Array(others), recordStep: !includeActive, completion: { [weak self] in
            if includeActive { self?.flashStatus(message) }
        }) { _, existing, preset in
            var p = existing
            p.rsfnet_style = styleValue ?? Int32(PC_RSFNET_NONE)
            p.rsfnet_amount = styleValue == nil ? 100 : clampedAmt
            if styleValue != nil { p.enabled_tools |= UInt32(PC_TOOL_AI_RETOUCH) }
            p.ai_sliders_applied = 0
            p.ai_base = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
            return (p, preset)
        }
    }

    func runVLMRetouch(prompt: String? = nil) {
        guard let workImg = workingProxy ?? interactiveProxy, let photo = activePhoto else { return }

        vlmTask?.cancel()
        isRunningVLM = true
        vlmStatusText = "Preparing image..."
        let goal = (prompt ?? vlmPrompt).trimmingCharacters(in: .whitespacesAndNewlines)
        let photoID = photo.id
        let gen = previewGeneration
        let presetImg = presetProxy
        let currentParams = editParams
        let report = portraitReport

        let telemetry = VLMPhotoTelemetry(
            mean_luma: sceneAnalysis?.raw.mean_luma ?? 0.5,
            dynamic_range: sceneAnalysis?.raw.dynamic_range ?? 0.5,
            warmth: sceneAnalysis?.raw.warmth ?? 0,
            saturation: sceneAnalysis?.raw.saturation ?? 0.3,
            shadow_clip_pct: histogram.shadowClipPct,
            highlight_clip_pct: histogram.highlightClipPct,
            is_portrait: report != nil || (sceneAnalysis?.raw.is_portrait_like == 1),
            blemish_count: report?.blemishSpots.count ?? 0,
            eye_dimness: report?.eyeDimness ?? 0,
            undereye_darkness: report?.undereyeDarkness ?? 0,
            skin_unevenness: report?.skinUnevenness ?? 0,
            face_underexposure: report?.faceUnderexposure ?? 0,
            iso: photo.iso,
            aperture: photo.aperture,
            focal_mm: photo.focalLength,
            is_raw: photo.isRaw
        )

        if preAIRetouchParams == nil && editParams.rsfnet_style == 0 && vlmResult == nil {
            preAIRetouchParams = editParams
        }

        vlmTask = Task { [weak self] in
            guard let self else { return }
            do {
                var enrichedTelemetry = telemetry
                let zonesTel = await Task.detached(priority: .userInitiated) { () -> VLMZonesTelemetry in
                    let sid = UInt32.random(in: 1...UInt32.max)
                    let alpha = SubjectMask.detect(in: workImg)
                    SubjectMask.store(alpha, for: sid)
                    let rep = workImg.analyzeZones(params: nil, subjectMaskID: alpha == nil ? 0 : sid)
                    return VLMZonesTelemetry(rep)
                }.value
                enrichedTelemetry.zones = zonesTel

                let plan = try await VLMRetouchWorker.shared.analyze(
                    image: workImg,
                    userPrompt: goal,
                    telemetry: enrichedTelemetry
                ) { status in
                    Task { @MainActor [weak self] in
                        if self?.activePhotoID == photoID && self?.isRunningVLM == true {
                            self?.vlmStatusText = status
                        }
                    }
                }
                guard !Task.isCancelled, self.activePhotoID == photoID, self.previewGeneration == gen else { return }

                self.vlmStatusText = "Refining & self-checking..."
                let (finalParams, critiqueNotes) = await Task.detached(priority: .userInitiated) {
                    VLMRetouchApplier.buildAndCritiqueParams(
                        plan: plan,
                        baseParams: currentParams,
                        workingImage: workImg,
                        presetImage: presetImg,
                        portraitReport: report
                    )
                }.value

                guard !Task.isCancelled, self.activePhotoID == photoID, self.previewGeneration == gen else { return }
                var enriched = plan
                if !critiqueNotes.isEmpty {
                    enriched.critique_notes = critiqueNotes
                }
                self.isRunningVLM = false
                self.vlmStatusText = ""
                self.vlmResult = enriched
                self.armFilterWash(direction: 1.0)
                self.updateParams({ $0 = finalParams }, commit: true)
                self.flashTriageToast(icon: "sparkles", text: "VLM: \(enriched.scene)", colorName: "warm")
            } catch {
                guard !Task.isCancelled, self.activePhotoID == photoID else { return }
                self.isRunningVLM = false
                self.vlmStatusText = ""
                self.flashStatus(error.localizedDescription)
            }
        }
    }

    func applyAIAuto() {
        PCHaptics.tap()
        if hasRSFNet {
            applySceneMatchedRetouch()
            return
        }
        guard let src = presetProxy ?? workingProxy else { return }
        guard aiAvailable else {
            flashStatus("AI model not loaded")
            return
        }
        isRunningAI = true
        let photoID = activePhotoID
        Task.detached(priority: .userInitiated) { [weak self] in
            let pred = AIEngine.predict(image: src, styleID: Int32(PC_AI_STYLE_AUTO))
            await MainActor.run { [weak self] in
                guard let self, self.activePhotoID == photoID else { return }
                self.isRunningAI = false
                guard let pred else {
                    self.flashStatus("AI prediction failed")
                    return
                }
                self.aiSceneSummary = pred.sceneSummary
                self.aiScenePills = pred.pills
                self.aiStyleParams[pred.chosenStyle] = pred.params
                self.activeAIStyleID = pred.chosenStyle
                self.activeAIFiveK = false
                self.activePresetID = 0
                self.activePresetBase = pred.params
                self.presetAmount = 1.0
                self.userModifiedDuringLoad = true
                let base = self.neutralPreservingGeometry()
                self.editParams = base.blended(with: pred.params, amount: 1.0)
                self.armFilterWash(direction: 1.0)
                self.scheduleRender(interactive: false)
                self.commitUndoSnapshot()
                let styleName = AIStyle(rawValue: pred.chosenStyle)?.title ?? "AI Auto"
                self.flashStatus("\(styleName) · \(pred.sceneSummary)")
            }
        }
    }

    func applyAIStyle(_ style: AIStyle, amount: Float = 1.0) {
        PCHaptics.tap()
        if let cached = aiStyleParams[style.rawValue] {
            userModifiedDuringLoad = true
            activeAIStyleID = style.rawValue
            activeAIFiveK = false
            activePresetID = 0
            activePresetBase = cached
            presetAmount = amount
            editParams = neutralPreservingGeometry().blended(with: cached, amount: amount)
            armFilterWash(direction: 1.0)
            scheduleRender(interactive: false)
            commitUndoSnapshot()
            return
        }
        guard let src = presetProxy ?? workingProxy, aiAvailable else { return }
        isRunningAI = true
        let photoID = activePhotoID
        Task.detached(priority: .userInitiated) { [weak self] in
            let pred = AIEngine.predict(image: src, styleID: style.rawValue)
            await MainActor.run { [weak self] in
                guard let self, self.activePhotoID == photoID else { return }
                self.isRunningAI = false
                guard let pred else { return }
                self.aiStyleParams[style.rawValue] = pred.params
                self.aiSceneSummary = pred.sceneSummary
                self.aiScenePills = pred.pills
                self.applyAIStyle(style, amount: amount)
            }
        }
    }

    func applyAIFiveKLUT(amount: Float = 0.85) {
        PCHaptics.tap()
        guard let src = presetProxy ?? workingProxy else { return }
        let cubePath = aiFiveKCubePath ?? catalog.dbURL.deletingLastPathComponent()
            .appendingPathComponent("ai_luts/fivek_\(activePhotoID ?? 0).cube").path

        let activate: () -> Void = { [weak self] in
            guard let self else { return }
            var p = pc_edit_params_t.makeDefault()
            writeCString(cubePath, to: &p.lut_path)
            p.lut_builtin_id = 0
            p.lut_amount = 100
            self.userModifiedDuringLoad = true
            self.activeAIFiveK = true
            self.activeAIStyleID = nil
            self.activePresetID = 0
            self.activePresetBase = p
            self.presetAmount = amount
            self.editParams = self.neutralPreservingGeometry().blended(with: p, amount: amount)
            self.armFilterWash(direction: 1.0)
            self.scheduleRender(interactive: false)
            self.commitUndoSnapshot()
            self.flashStatus("Applied AI FiveK 3D LUT")
        }

        if FileManager.default.fileExists(atPath: cubePath) {
            activate()
            return
        }
        guard aiHas3DLUT else { return }
        isRunningAI = true
        Task.detached(priority: .userInitiated) { [weak self] in
            let ok = AIEngine.generateAdaptiveCube(image: src, to: cubePath) != nil
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isRunningAI = false
                if ok {
                    self.aiFiveKCubePath = cubePath
                    activate()
                }
            }
        }
    }

    private func neutralPreservingGeometry() -> pc_edit_params_t {
        editParams.neutralPreservingGeometry
    }

    func applyPreset(_ preset: PresetItem, amount: Float? = nil, washDirection: Float = 1.0) {
        PCHaptics.tap()
        let wasHovered = (hoverPreviewKey == "preset:\(preset.id)" && hoverPreviewImage != nil && (amount == nil || abs((amount ?? 1.0) - 1.0) < 0.01))
        if wasHovered, let hp = hoverPreviewImage {
            renderedImage = hp
        }
        endHoverPreview()
        hoverPreviewCache.removeAll()
        userModifiedDuringLoad = true
        let amt = amount ?? 1.0
        activePresetID = preset.id
        activeAIStyleID = nil
        activeAIFiveK = false
        activePresetBase = preset.params
        presetAmount = amt
        editParams = neutralPreservingGeometry().blended(with: preset.params, amount: amt)
        if !wasHovered {
            armFilterWash(direction: washDirection)
        }
        scheduleRender(interactive: false)
        commitUndoSnapshot(syncSelection: false)
        if selectedPhotoIDs.count > 1 {
            let others = selectedPhotoIDs.subtracting(activePhotoID.map { [$0] } ?? [])
            if !others.isEmpty {
                let presetID = preset.id
                let presetParams = preset.params
                let message = "Applied '\(preset.name)' to \(selectedPhotoIDs.count) photo(s)"
                applyToOtherSelected(completion: { [weak self] in self?.flashStatus(message) }) { _, existing, _ in
                    (existing.neutralPreservingGeometry.blended(with: presetParams, amount: amt), (presetID, amt))
                }
            }
        }
    }

    func applyPresetToPhotos(_ preset: PresetItem, photoIDs: Set<Int64>) {
        var others = photoIDs
        if let aid = activePhotoID, photoIDs.contains(aid) {
            others.remove(aid)
            applyPreset(preset, amount: 1.0)
            flushSave()
        }
        let presetID = preset.id
        let presetParams = preset.params
        if !others.isEmpty {
            // Each photo keeps its own crop and rotation
            applyBatch(to: Array(others), recordStep: others.count < photoIDs.count) { _, existing, _ in
                (existing.neutralPreservingGeometry.blended(with: presetParams, amount: 1.0), (presetID, 1.0))
            }
        }
        flashStatus("Applied '\(preset.name)' to \(photoIDs.count) photo(s)")
    }

    func setPresetAmount(_ amount: Float, commit: Bool) {
        userModifiedDuringLoad = true
        presetAmount = min(max(amount, 0), 1)
        guard let target = activePresetBase else { return }
        editParams = neutralPreservingGeometry().blended(with: target, amount: presetAmount)
        scheduleRender(interactive: !commit)
        if commit {
            commitUndoSnapshot(syncSelection: false)
            if selectedPhotoIDs.count > 1 {
                let pid = activePresetID
                let amt = presetAmount
                applyToOtherSelected { _, existing, _ in
                    (existing.neutralPreservingGeometry.blended(with: target, amount: amt), (pid, amt))
                }
            }
        } else {
            scheduleSave()
        }
    }

    func saveCustomPreset(name: String, category: String, tags: String, description: String) {
        let params = editParams
        Task {
            if let id = await catalog.savePreset(name: name, category: category, tags: tags, description: description, params: params) {
                await refreshPresets()
                activePresetID = id
                activePresetBase = params
                presetAmount = 1.0
                flashStatus("Saved preset '\(name)'")
            }
        }
    }

    func togglePresetFavorite(_ preset: PresetItem) {
        let newVal = !preset.isFavorite
        catalog.setPresetFavorite(id: preset.id, isFavorite: newVal)
        if let idx = presets.firstIndex(where: { $0.id == preset.id }) {
            presets[idx].isFavorite = newVal
        }
    }

    func deletePreset(_ preset: PresetItem) {
        guard !preset.isBuiltin else { return }
        catalog.deletePreset(id: preset.id)
        presets.removeAll { $0.id == preset.id }
        thumbStore.presetPreviews.removeValue(forKey: preset.id)
        if activePresetID == preset.id {
            activePresetID = 0
            activePresetBase = nil
        }
    }

    func importPresetFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "pcpreset") ?? .json, .json]
        panel.prompt = "Import Preset"
        if panel.runModal() == .OK, let url = panel.url {
            Task { await importPreset(from: url) }
        }
    }

    func importPreset(from url: URL) async {
        var rec = pc_preset_record_t()
        guard url.path.withCString({ pc_preset_import_file($0, &rec) }) == PC_OK else {
            flashStatus("Could not import preset file")
            return
        }
        let name = cString(rec.name)
        let id = await catalog.savePreset(
            name: name, category: cString(rec.category), tags: cString(rec.tags),
            description: cString(rec.description), params: rec.params
        )
        guard id != nil else {
            flashStatus("Could not save the imported preset")
            return
        }
        await refreshPresets()
        flashStatus("Imported preset '\(name)'")
    }

    func exportActivePresetFile() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(activePresetName).pcpreset"
        panel.allowedContentTypes = [UTType(filenameExtension: "pcpreset") ?? .json]
        if panel.runModal() == .OK, let url = panel.url {
            var rec = pc_preset_record_t()
            writeCString(activePresetName, to: &rec.name)
            writeCString("Custom", to: &rec.category)
            writeCString("", to: &rec.tags)
            writeCString("Exported from PhotoCat", to: &rec.description)
            rec.params = editParams
            let st = url.path.withCString { pc_preset_export_file(&rec, $0) }
            flashStatus(st == PC_OK ? "Preset exported" : "Failed to export preset")
        }
    }

    func importCubeLUT() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .data]
        panel.prompt = "Select LUT"
        if panel.runModal() == .OK, let url = panel.url {
            updateParams({ p in
                writeCString(url.path, to: &p.lut_path)
                p.lut_builtin_id = 0
                if p.lut_amount < 5 { p.lut_amount = 80 }
            }, commit: true)
            flashStatus("Loaded LUT: \(url.lastPathComponent)")
        }
    }

    // MARK: - Rating, Flags, Favorites, Albums

    func setRating(_ rating: Int, for ids: Set<Int64>? = nil) {
        let targets = resolveActionTargets(ids)
        guard !targets.isEmpty else { return }
        PCHaptics.level()
        for id in targets {
            catalog.setRating(photoID: id, rating: rating)
            if let idx = photos.firstIndex(where: { $0.id == id }) {
                photos[idx].rating = rating
            }
        }
        if ids == nil {
            if mode != .catalog {
                let stars = rating > 0 ? String(repeating: "★", count: rating) + String(repeating: "☆", count: 5 - rating) : "No Rating"
                flashTriageToast(icon: rating > 0 ? "star.fill" : "star", text: stars, colorName: "amber")
                if autoAdvanceCulling {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                        self?.navigatePhoto(delta: 1)
                    }
                }
            } else {
                let label = rating > 0 ? "Rated \(rating)★" : "Cleared rating for"
                flashStatus("\(label) \(targets.count) photo\(targets.count == 1 ? "" : "s")")
            }
        }
    }

    func setFlag(_ flag: Int, for ids: Set<Int64>? = nil) {
        let targets = resolveActionTargets(ids)
        guard !targets.isEmpty else { return }
        PCHaptics.alignment()
        for id in targets {
            catalog.setFlag(photoID: id, flag: flag)
            if let idx = photos.firstIndex(where: { $0.id == id }) {
                photos[idx].flag = flag
            }
        }
        Task {
            let (c, _, _) = await catalog.fetchSidebarData()
            counts = c
        }
        if ids == nil {
            if mode != .catalog {
                if flag == 1 {
                    flashTriageToast(icon: "flag.fill", text: "Picked", colorName: "green")
                } else if flag == -1 {
                    flashTriageToast(icon: "xmark.circle.fill", text: "Rejected", colorName: "red")
                } else {
                    flashTriageToast(icon: "flag", text: "Cleared", colorName: "amber")
                }
                if autoAdvanceCulling && flag != 0 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                        self?.navigatePhoto(delta: 1)
                    }
                }
            } else {
                let verb = flag == 1 ? "Picked" : (flag == -1 ? "Rejected" : "Cleared flag for")
                flashStatus("\(verb) \(targets.count) photo\(targets.count == 1 ? "" : "s")")
            }
        }
    }

    func toggleFavorite(for photoID: Int64? = nil) {
        if photoID == nil && selectedPhotoIDs.count > 1 {
            let refPhoto = activePhotoID.flatMap { aid in
                selectedPhotoIDs.contains(aid) ? photos.first(where: { $0.id == aid }) : nil
            } ?? photos.first(where: { selectedPhotoIDs.contains($0.id) })
            guard let refPhoto else { return }
            PCHaptics.alignment()
            setFavorite(!refPhoto.isFavorite, for: selectedPhotoIDs)
            return
        }
        guard let id = photoID ?? activePhotoID,
              let idx = photos.firstIndex(where: { $0.id == id }) else { return }
        PCHaptics.alignment()
        let newVal = !photos[idx].isFavorite
        photos[idx].isFavorite = newVal
        catalog.setFavorite(photoID: id, isFavorite: newVal)
        Task {
            let (c, _, _) = await catalog.fetchSidebarData()
            counts = c
        }
        if photoID == nil && mode != .catalog {
            flashTriageToast(icon: newVal ? "heart.fill" : "heart", text: newVal ? "Favorite" : "Unfavorited", colorName: "pink")
        }
    }

    private func resolveActionTargets(_ ids: Set<Int64>?) -> Set<Int64> {
        if let ids, !ids.isEmpty { return ids }
        if !selectedPhotoIDs.isEmpty { return selectedPhotoIDs }
        if let aid = activePhotoID { return [aid] }
        return []
    }

    func setFavorite(_ isFavorite: Bool, for ids: Set<Int64>? = nil) {
        let targets = resolveActionTargets(ids)
        guard !targets.isEmpty else { return }
        for id in targets {
            if let idx = photos.firstIndex(where: { $0.id == id }) {
                photos[idx].isFavorite = isFavorite
            }
        }
        Task {
            await catalog.setFavorite(isFavorite, photoIDs: targets)
            let (c, _, _) = await catalog.fetchSidebarData()
            counts = c
        }
        flashStatus("\(isFavorite ? "Favorited" : "Removed favorite for") \(targets.count) photo\(targets.count == 1 ? "" : "s")")
    }

    func clearLocation(for ids: Set<Int64>? = nil) {
        let targets = resolveActionTargets(ids)
        guard !targets.isEmpty else { return }
        for id in targets {
            if let idx = photos.firstIndex(where: { $0.id == id }) {
                photos[idx].hasGPS = false
                photos[idx].gpsLat = 0
                photos[idx].gpsLon = 0
                photos[idx].geoSource = 0
                photos[idx].geoConfidence = 0
                photos[idx].locationCountry = ""
                photos[idx].locationCity = ""
                photos[idx].locationLabel = ""
            }
        }
        Task {
            await catalog.clearPhotoLocations(photoIDs: targets)
            await refreshCatalog()
        }
        flashStatus("Cleared location for \(targets.count) photo\(targets.count == 1 ? "" : "s")")
    }

    func clearEdits(for ids: Set<Int64>? = nil) {
        let targets = resolveActionTargets(ids)
        guard !targets.isEmpty else { return }
        if let aid = activePhotoID, targets.contains(aid) {
            userModifiedDuringLoad = true
            preAIRetouchParams = nil
            activePresetID = 0
            editParams = .makeDefault()
            commitUndoSnapshot()
            scheduleRender(interactive: false)
        }
        for id in targets {
            if let idx = photos.firstIndex(where: { $0.id == id }) {
                photos[idx].isEdited = false
            }
        }
        Task {
            await catalog.clearEdits(photoIDs: targets)
            await refreshCatalog()
        }
        flashStatus("Cleared edits for \(targets.count) photo\(targets.count == 1 ? "" : "s")")
    }

    func clearAllAttributes(for ids: Set<Int64>? = nil) {
        let targets = resolveActionTargets(ids)
        guard !targets.isEmpty else { return }
        if let aid = activePhotoID, targets.contains(aid) {
            userModifiedDuringLoad = true
            preAIRetouchParams = nil
            activePresetID = 0
            editParams = .makeDefault()
            commitUndoSnapshot()
            scheduleRender(interactive: false)
        }
        for id in targets {
            catalog.setRating(photoID: id, rating: 0)
            catalog.setFlag(photoID: id, flag: 0)
            if let idx = photos.firstIndex(where: { $0.id == id }) {
                photos[idx].isEdited = false
                photos[idx].rating = 0
                photos[idx].flag = 0
                photos[idx].isFavorite = false
                photos[idx].hasGPS = false
                photos[idx].gpsLat = 0
                photos[idx].gpsLon = 0
                photos[idx].geoSource = 0
                photos[idx].geoConfidence = 0
                photos[idx].locationCountry = ""
                photos[idx].locationCity = ""
                photos[idx].locationLabel = ""
            }
        }
        Task {
            await catalog.clearEdits(photoIDs: targets)
            await catalog.clearPhotoLocations(photoIDs: targets)
            await catalog.clearPhotoAI(photoIDs: targets)
            await catalog.setFavorite(false, photoIDs: targets)
            await refreshCatalog()
        }
        flashStatus("Cleared edits & metadata for \(targets.count) photo\(targets.count == 1 ? "" : "s")")
    }

    // MARK: - AI Auto-Cataloging by Criteria (Apple Vision ANE)

    func cancelAIAutoCatalog() {
        aiCatalogTask?.cancel()
        aiCatalogTask = nil
        isOrganizingAI = false
        aiOrganizeStatus = ""
        flashStatus("AI cataloging cancelled")
    }

    func clearAITags(for ids: Set<Int64>? = nil) {
        let targets = resolveActionTargets(ids)
        guard !targets.isEmpty else { return }
        for id in targets {
            if let idx = photos.firstIndex(where: { $0.id == id }) {
                photos[idx].aiAnalyzed = false
                photos[idx].aiCategory = ""
                photos[idx].aiTags = ""
                photos[idx].aiLighting = ""
                photos[idx].aiFaceCount = 0
                photos[idx].aiEyesClosed = false
                photos[idx].aiSharpness = 0
                photos[idx].aiAesthetic = 0
                photos[idx].aiQualityBucket = ""
                photos[idx].aiBurstGroup = 0
                photos[idx].aiIsBurstBest = false
            }
        }
        Task {
            await catalog.clearPhotoAI(photoIDs: targets)
            await refreshCatalog()
        }
        flashStatus("Cleared AI tags for \(targets.count) photo\(targets.count == 1 ? "" : "s")")
    }

    // MARK: - AI Magic Batch Studio (Auto-Enhance + LAION Aesthetic V2 Culling)

    func runAIMagicBatch(options: AIMagicOptions? = nil) {
        guard !isRunningAIMagic else { return }
        let opts = options ?? aiMagicOptions
        aiMagicOptions = opts
        flushSave()
        isRunningAIMagic = true
        aiMagicProgress = 0
        aiMagicTotal = 0
        aiMagicStatus = "Scanning catalog..."

        let cat = catalog
        let currentView = activeView
        let currentSearch = searchText
        let currentMinRating = minRating
        let currentFlag = flagFilter
        let currentRawOnly = rawOnly
        let currentEditedOnly = editedOnly
        let currentSortField = sortField
        let currentSortDesc = sortDesc
        let selectedSnapshot = selectedPhotoIDs
        let startedAt = CFAbsoluteTimeGetCurrent()

        aiMagicTask = Task { [weak self] in
            let targets: [PhotoItem]
            switch opts.scope {
            case .all:
                targets = await cat.fetchPhotos(
                    view: .all, search: "", minRating: 0, flagFilter: -2,
                    rawOnly: false, editedOnly: false, sortField: .dateTaken, sortDesc: false
                )
            case .currentView:
                targets = await cat.fetchPhotos(
                    view: currentView, search: currentSearch, minRating: currentMinRating,
                    flagFilter: currentFlag, rawOnly: currentRawOnly, editedOnly: currentEditedOnly,
                    sortField: currentSortField, sortDesc: currentSortDesc
                )
            case .selected:
                let all = await cat.fetchPhotos(
                    view: .all, search: "", minRating: 0, flagFilter: -2,
                    rawOnly: false, editedOnly: false, sortField: .dateTaken, sortDesc: false
                )
                targets = all.filter { selectedSnapshot.contains($0.id) }
            }

            guard !Task.isCancelled else { return }
            guard !targets.isEmpty else {
                await MainActor.run { [weak self] in
                    self?.isRunningAIMagic = false
                    self?.aiMagicStatus = ""
                    self?.flashStatus("No photos in selected scope")
                }
                return
            }

            await MainActor.run { [weak self] in
                self?.aiMagicTotal = targets.count
                self?.aiMagicStatus = "Scoring photos..."
            }

            var interim: [AIMagicInterimEntry] = []
            interim.reserveCapacity(targets.count)
            var usedLAIONAny = false
            var lastProgressUpdate: CFAbsoluteTime = 0

            for (idx, photo) in targets.enumerated() {
                if Task.isCancelled { break }
                let now = CFAbsoluteTimeGetCurrent()
                if idx == 0 || idx == targets.count - 1 || now - lastProgressUpdate >= 0.10 {
                    lastProgressUpdate = now
                    await MainActor.run { [weak self] in
                        self?.aiMagicProgress = idx
                        self?.aiMagicStatus = photo.filename
                    }
                }
                let (existingParams, _, _) = await cat.loadEdits(photoID: photo.id)
                let entry = await Task.detached(priority: .utility) {
                    AIMagicEngine.processPhoto(photo: photo, existingParams: existingParams, options: opts)
                }.value
                if let entry {
                    if entry.usedLAION { usedLAIONAny = true }
                    interim.append(entry)
                }
            }

            guard !Task.isCancelled else {
                await MainActor.run { [weak self] in
                    self?.isRunningAIMagic = false
                    self?.aiMagicStatus = ""
                }
                return
            }

            let finalResults = AIMagicEngine.finalizeVerdicts(entries: &interim)

            // Remember how to undo this run before changing anything
            var presetsBefore: [Int64: (Int64, Float)] = [:]
            for res in finalResults where res.enhanced {
                let (_, pid, amt) = await cat.loadEdits(photoID: res.id)
                presetsBefore[res.id] = (pid, amt)
            }
            let flagsApplied = opts.recommendCull && opts.autoApplyFlagsAndRatings
            await MainActor.run { [weak self] in
                self?.storeAIMagicUndo(AIMagicUndoLog(results: finalResults, presetsBefore: presetsBefore, flagsApplied: flagsApplied))
            }

            // Persist enhancements, AI metadata, and optional Pick/Reject flags & ratings
            var enhancedActive = false
            let activeID = await MainActor.run { self?.activePhotoID }
            for res in finalResults {
                if res.enhanced {
                    cat.saveEdits(photoID: res.id, params: res.afterParams, presetID: 0, presetAmount: 1.0)
                    if res.id == activeID {
                        enhancedActive = true
                    }
                }
                if opts.recommendCull && opts.autoApplyFlagsAndRatings {
                    cat.setFlag(photoID: res.id, flag: res.suggestedFlag)
                    if res.suggestedRating > 0 {
                        cat.setRating(photoID: res.id, rating: res.suggestedRating)
                    }
                }
            }
            for e in interim {
                await cat.setPhotoAI(photoID: e.photo.id, ai: e.analysis.toCRecord)
            }

            let elapsed = CFAbsoluteTimeGetCurrent() - startedAt
            let report = AIMagicReport(
                results: finalResults,
                durationSeconds: elapsed,
                usedLAIONModel: usedLAIONAny
            )

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isRunningAIMagic = false
                self.aiMagicProgress = targets.count
                self.aiMagicStatus = ""
                self.lastAIMagicReport = report
                self.thumbnailRevision += 1
                PCHaptics.level()

                if enhancedActive, let activeID, let activeRes = finalResults.first(where: { $0.id == activeID }) {
                    self.editParams = activeRes.afterParams
                    self.activePresetID = 0
                    self.activePresetBase = nil
                    self.commitUndoSnapshot()
                    self.scheduleRender(interactive: false)
                }

                Task {
                    await self.refreshCatalog()
                    let (c, _, _) = await self.catalog.fetchSidebarData()
                    self.counts = c
                }
                self.flashStatus("AI Magic done · \(report.enhancedCount) enhanced · \(report.keepCount) keep · \(report.removeCount) remove")
            }
        }
    }

    func cancelAIMagicBatch() {
        aiMagicTask?.cancel()
        aiMagicTask = nil
        isRunningAIMagic = false
        aiMagicStatus = ""
    }

    func applyAIMagicRecommendations() {
        guard let report = lastAIMagicReport else { return }
        if var undo = aiMagicUndo {
            for i in undo.entries.indices {
                guard let res = report.results.first(where: { $0.id == undo.entries[i].photoID }) else { continue }
                undo.entries[i].appliedFlag = res.suggestedFlag
                undo.entries[i].appliedRating = res.suggestedRating > 0 ? res.suggestedRating : undo.entries[i].beforeRating
            }
            storeAIMagicUndo(undo)
        }
        for res in report.results {
            catalog.setFlag(photoID: res.id, flag: res.suggestedFlag)
            if res.suggestedRating > 0 {
                catalog.setRating(photoID: res.id, rating: res.suggestedRating)
            }
            if let idx = photos.firstIndex(where: { $0.id == res.id }) {
                photos[idx].flag = res.suggestedFlag
                if res.suggestedRating > 0 { photos[idx].rating = res.suggestedRating }
            }
        }
        Task {
            let (c, _, _) = await catalog.fetchSidebarData()
            counts = c
        }
        flashStatus("Applied Keep/Remove flags & ratings to \(report.results.count) photos")
    }

    func setAIMagicResultVerdict(photoID: Int64, verdict: AIMagicVerdict) {
        guard var report = lastAIMagicReport,
              let idx = report.results.firstIndex(where: { $0.id == photoID }) else { return }
        PCHaptics.alignment()
        let flag: Int = (verdict == .keep) ? Int(PC_FLAG_PICKED) : ((verdict == .remove) ? Int(PC_FLAG_REJECTED) : Int(PC_FLAG_NONE))
        report.results[idx].verdict = verdict
        report.results[idx].suggestedFlag = flag
        lastAIMagicReport = report
        if var undo = aiMagicUndo, let i = undo.entries.firstIndex(where: { $0.photoID == photoID }) {
            undo.entries[i].appliedFlag = flag
            storeAIMagicUndo(undo)
        }
        catalog.setFlag(photoID: photoID, flag: flag)
        if let pIdx = photos.firstIndex(where: { $0.id == photoID }) {
            photos[pIdx].flag = flag
        }
        Task {
            let (c, _, _) = await catalog.fetchSidebarData()
            counts = c
        }
    }

    private func storeAIMagicUndo(_ log: AIMagicUndoLog?) {
        aiMagicUndo = log
        if let log {
            log.save(to: aiMagicUndoURL)
        } else {
            try? FileManager.default.removeItem(at: aiMagicUndoURL)
        }
    }

    /// Restores edits, flags and ratings from before the last run, also after a restart.
    /// Anything changed by hand since then is left alone.
    func revertLastAIMagic() {
        guard let undo = aiMagicUndo else { return }
        PCHaptics.alignment()
        flushSave()
        let cat = catalog
        Task {
            var current: [Int64: PhotoItem] = [:]
            for p in await cat.fetchPhotos(
                view: .all, search: "", minRating: 0, flagFilter: -2,
                rawOnly: false, editedOnly: false, sortField: .added, sortDesc: true
            ) { current[p.id] = p }

            var kept = 0
            for e in undo.entries {
                guard let photo = current[e.photoID] else { continue }
                if let beforeJSON = e.beforeEdits, let before = pc_edit_params_t(json: beforeJSON) {
                    let (now, _, _) = await cat.loadEdits(photoID: e.photoID)
                    if now.jsonString == e.afterEdits {
                        cat.saveEdits(photoID: e.photoID, params: before, presetID: e.beforePresetID, presetAmount: e.beforePresetAmount)
                        if e.photoID == activePhotoID {
                            editParams = before
                            activePresetID = e.beforePresetID
                            presetAmount = e.beforePresetAmount
                            activePresetBase = presets.first(where: { $0.id == e.beforePresetID })?.params
                            commitUndoSnapshot()
                            scheduleRender(interactive: false)
                        }
                    } else {
                        kept += 1
                    }
                }
                if photo.flag == e.appliedFlag { cat.setFlag(photoID: e.photoID, flag: e.beforeFlag) }
                if photo.rating == e.appliedRating { cat.setRating(photoID: e.photoID, rating: e.beforeRating) }
            }
            storeAIMagicUndo(nil)
            lastAIMagicReport = nil
            await refreshCatalog()
            flashStatus("Reverted AI Magic for \(undo.entries.count - kept) photos"
                + (kept > 0 ? " · \(kept) edited since then kept" : ""))
        }
    }

    func runAIAutoCatalog(criteria: AICatalogCriteria? = nil) {
        guard !isOrganizingAI else { return }
        let cfg = criteria ?? aiCriteria
        guard cfg.anyCriterionEnabled else {
            flashStatus("Enable at least one AI criterion")
            return
        }
        aiCriteria = cfg
        isOrganizingAI = true
        aiOrganizeProgress = 0
        aiOrganizeTotal = 0
        aiOrganizeStatus = "Scanning catalog..."

        let cat = catalog
        let currentScope = cfg.scope
        let currentView = activeView
        let currentSearch = searchText
        let currentMinRating = minRating
        let currentFlag = flagFilter
        let currentRawOnly = rawOnly
        let currentEditedOnly = editedOnly
        let currentSortField = sortField
        let currentSortDesc = sortDesc
        let selectedSnapshot = selectedPhotoIDs

        aiCatalogTask = Task { [weak self] in
            let candidatePool: [PhotoItem]
            switch currentScope {
            case .all:
                candidatePool = await cat.fetchPhotos(
                    view: .all, search: "", minRating: 0, flagFilter: -2,
                    rawOnly: false, editedOnly: false, sortField: .dateTaken, sortDesc: false
                )
            case .currentView:
                candidatePool = await cat.fetchPhotos(
                    view: currentView, search: currentSearch, minRating: currentMinRating,
                    flagFilter: currentFlag, rawOnly: currentRawOnly, editedOnly: currentEditedOnly,
                    sortField: currentSortField, sortDesc: currentSortDesc
                )
            case .selected:
                let all = await cat.fetchPhotos(
                    view: .all, search: "", minRating: 0, flagFilter: -2,
                    rawOnly: false, editedOnly: false, sortField: .dateTaken, sortDesc: false
                )
                candidatePool = all.filter { selectedSnapshot.contains($0.id) }
            }

            let targets = cfg.reanalyzeExisting
                ? candidatePool
                : candidatePool.filter { !$0.aiAnalyzed }

            guard !Task.isCancelled else { return }
            guard !targets.isEmpty else {
                await MainActor.run { [weak self] in
                    self?.isOrganizingAI = false
                    self?.aiOrganizeStatus = ""
                    self?.flashStatus("All photos in scope already analyzed")
                }
                return
            }

            await MainActor.run { [weak self] in
                self?.aiOrganizeTotal = targets.count
                self?.aiOrganizeStatus = "Analyzing 0 / \(targets.count)..."
            }

            let maxConcurrent = 4
            var results: [AICatalogPhotoAnalysis] = []
            results.reserveCapacity(targets.count)

            await withTaskGroup(of: AICatalogPhotoAnalysis?.self) { group in
                var nextIdx = 0
                func enqueueNext() {
                    guard !Task.isCancelled, nextIdx < targets.count else { return }
                    let photo = targets[nextIdx]
                    nextIdx += 1
                    group.addTask(priority: .utility) {
                        AICatalogEngine.analyze(photo: photo, criteria: cfg)
                    }
                }
                for _ in 0..<min(maxConcurrent, targets.count) {
                    enqueueNext()
                }
                var done = 0
                for await item in group {
                    if Task.isCancelled {
                        group.cancelAll()
                        return
                    }
                    done += 1
                    if let item { results.append(item) }
                    if done % 2 == 0 || done == targets.count {
                        let d = done
                        await MainActor.run { [weak self] in
                            self?.aiOrganizeProgress = d
                            self?.aiOrganizeStatus = "Analyzing \(d) / \(targets.count)..."
                        }
                    }
                    enqueueNext()
                }
            }

            guard !Task.isCancelled else { return }

            if cfg.detectBurstsAndDuplicates && results.count >= 2 {
                await MainActor.run { [weak self] in
                    self?.aiOrganizeStatus = "Grouping similar bursts..."
                }
                AICatalogEngine.clusterBursts(items: &results)
            }

            await MainActor.run { [weak self] in
                self?.aiOrganizeStatus = "Saving metadata..."
            }

            for item in results {
                if Task.isCancelled { return }
                await cat.setPhotoAI(photoID: item.photoID, ai: item.toCRecord)
                if cfg.autoPickBest && (item.qualityBucket == "Best" || item.isBurstBest) {
                    cat.setFlag(photoID: item.photoID, flag: 1)
                } else if cfg.autoRejectDefects && (item.qualityBucket == "Blurry" || item.eyesClosed) {
                    cat.setFlag(photoID: item.photoID, flag: -1)
                }
            }

            // Optional automatic album creation by AI category and/or custom keywords
            if cfg.autoCreateAlbums {
                let (_, _, existingAlbums) = await cat.fetchSidebarData()
                var albumMap = Dictionary(uniqueKeysWithValues: existingAlbums.map { ($0.name, $0.id) })
                func ensureAlbum(_ name: String) async -> Int64? {
                    if let existing = albumMap[name] { return existing }
                    if let created = await cat.createAlbum(name: name) {
                        albumMap[name] = created
                        return created
                    }
                    return nil
                }

                let byCategory = Dictionary(grouping: results, by: \.category)
                for (category, items) in byCategory where !category.isEmpty && items.count >= 1 {
                    if let aid = await ensureAlbum("AI · \(category)") {
                        for item in items {
                            cat.addPhoto(item.photoID, toAlbum: aid)
                        }
                    }
                }

                let trimmedKW = cfg.customKeywords.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedKW.isEmpty {
                    let matched = results.filter { AICatalogEngine.matchesCustomKeywords(trimmedKW, analysis: $0) }
                    if !matched.isEmpty, let aid = await ensureAlbum("AI · \(trimmedKW)") {
                        for item in matched {
                            cat.addPhoto(item.photoID, toAlbum: aid)
                        }
                    }
                }
            }

            guard !Task.isCancelled else { return }
            let count = results.count
            let bestCount = results.filter { $0.qualityBucket == "Best" }.count
            let burstCount = Set(results.compactMap { $0.burstGroup > 0 ? $0.burstGroup : nil }).count
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isOrganizingAI = false
                self.aiOrganizeStatus = ""
                self.aiCatalogTask = nil
                Task { await self.refreshCatalog() }
                if burstCount > 0 {
                    self.flashStatus("AI cataloged \(count) photos · \(bestCount) best · \(burstCount) bursts")
                } else {
                    self.flashStatus("AI cataloged \(count) photos · \(bestCount) best")
                }
            }
        }
    }

    /// Changes that ⌘Z cannot bring back
    struct BulkAction: Identifiable {
        enum Kind { case clearEdits, clearLocation, clearAITags, clearRating, clearFlag, removeFavorite, clearAll, remove }
        let id = UUID()
        let kind: Kind
        let photoIDs: Set<Int64>

        private var count: String { photoIDs.count == 1 ? "this photo" : "\(photoIDs.count) photos" }
        var title: String {
            switch kind {
            case .clearEdits: return "Clear edits on \(count)?"
            case .clearLocation: return "Clear the location of \(count)?"
            case .clearAITags: return "Clear AI tags on \(count)?"
            case .clearRating: return "Clear the rating of \(count)?"
            case .clearFlag: return "Clear the flag on \(count)?"
            case .removeFavorite: return "Remove \(count) from favorites?"
            case .clearAll: return "Clear edits, ratings, flags and tags on \(count)?"
            case .remove: return "Remove \(count) from the catalog?"
            }
        }
        var button: String {
            switch kind {
            case .clearEdits: return "Clear Edits"
            case .clearLocation: return "Clear Location"
            case .clearAITags: return "Clear AI Tags"
            case .clearRating: return "Clear Rating"
            case .clearFlag: return "Clear Flag"
            case .removeFavorite: return "Remove"
            case .clearAll: return "Clear All"
            case .remove: return "Remove"
            }
        }
        var message: String {
            (kind == .remove ? "The files stay on disk, but their edits and ratings are removed. " : "")
                + "Undo can't restore this. A copy of the catalog is saved first: File > Show Catalog Backups."
        }
    }

    /// Asks before a change that Undo can't restore. Clearing one thing on a single photo stays one click.
    func request(_ kind: BulkAction.Kind, for ids: Set<Int64>? = nil) {
        let targets = resolveActionTargets(ids)
        guard !targets.isEmpty else { return }
        let action = BulkAction(kind: kind, photoIDs: targets)
        if targets.count == 1 && kind != .clearAll && kind != .remove {
            apply(action)
        } else {
            pendingBulkAction = action
        }
    }

    func perform(_ action: BulkAction) async {
        flushSave()
        guard await catalog.backup() != nil else {
            flashStatus("Nothing was changed: the catalog backup could not be saved")
            return
        }
        apply(action)
    }

    private func apply(_ action: BulkAction) {
        switch action.kind {
        case .clearEdits: clearEdits(for: action.photoIDs)
        case .clearLocation: clearLocation(for: action.photoIDs)
        case .clearAITags: clearAITags(for: action.photoIDs)
        case .clearRating: setRating(0, for: action.photoIDs)
        case .clearFlag: setFlag(0, for: action.photoIDs)
        case .removeFavorite: setFavorite(false, for: action.photoIDs)
        case .clearAll: clearAllAttributes(for: action.photoIDs)
        case .remove: removePhotos(action.photoIDs)
        }
    }

    func showCatalogBackups() {
        try? FileManager.default.createDirectory(at: catalog.backupDirURL, withIntermediateDirectories: true)
        NSWorkspace.shared.open(catalog.backupDirURL)
    }

    /// Scene words for the open photo; a detected face wins over the colour-based guess
    var scenePills: [String] {
        if !aiScenePills.isEmpty { return aiScenePills }
        let pills = sceneAnalysis?.pills ?? []
        guard knownToShowPeople == true else { return pills }
        return ["People"] + pills.filter { $0 != "Landscape" && $0 != "Portrait" }
    }

    func removePhotos(_ ids: Set<Int64>) {
        for id in ids {
            catalog.removePhoto(photoID: id)
        }
        selectedPhotoIDs.subtract(ids)
        Task { await refreshCatalog() }
    }

    func createAlbum(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        Task {
            _ = await catalog.createAlbum(name: trimmed)
            await refreshCatalog()
        }
    }

    func deleteAlbum(_ album: AlbumItem) {
        catalog.deleteAlbum(id: album.id)
        if case .album(let id, _) = activeView, id == album.id {
            activeView = .all
        }
        Task { await refreshCatalog() }
    }

    func addPhotos(_ photoIDs: Set<Int64>, toAlbum albumID: Int64) {
        for pid in photoIDs {
            catalog.addPhoto(pid, toAlbum: albumID)
        }
        Task { await refreshCatalog() }
    }

    // MARK: - Full-Res Export

    func performExport(settings: ExportSettings, scope: ExportScope? = nil) {
        let resolvedScope = scope ?? exportScope
        guard let dstFolder = settings.destinationFolder else { return }

        let initialTargets: [PhotoItem]
        switch resolvedScope {
        case .active:
            initialTargets = activePhoto.map { [$0] } ?? []
        case .selected:
            let sel = photos.filter { selectedPhotoIDs.contains($0.id) }
            initialTargets = !sel.isEmpty ? sel : (activePhoto.map { [$0] } ?? [])
        case .picks:
            initialTargets = photos.filter { $0.flag == 1 }
        }

        let opts = settings.rawOptions
        let ext = settings.fileExtension
        let suffix = settings.suffix
        let revealInFinder = settings.openInFinder
        let includeMetadata = settings.includeMetadata
        let includeLocation = settings.includeLocation
        let srScale = settings.superResScale
        let catalogRef = catalog
        flushSave()

        isExporting = true
        exportProgress = 0
        exportCurrentIndex = 0
        exportTotalCount = initialTargets.count

        Task.detached(priority: .userInitiated) { [weak self] in
            var targets = initialTargets
            if resolvedScope == .picks && targets.isEmpty {
                targets = await catalogRef.fetchPhotos(
                    view: .picks, search: "", minRating: 0, flagFilter: -2,
                    rawOnly: false, editedOnly: false, sortField: .added, sortDesc: true
                )
            }
            guard !targets.isEmpty else {
                await MainActor.run { [weak self] in
                    self?.isExporting = false
                    self?.flashStatus("No photos match export scope")
                }
                return
            }
            let totalCount = targets.count
            await MainActor.run { [weak self] in
                self?.exportTotalCount = totalCount
            }

            let maxConcurrent = ExportSettings.concurrency(
                largestPixelCount: targets.map { $0.width * $0.height }.max() ?? 0)
            var okCount = 0
            var completed = 0
            var exportedURLs: [URL] = []

            await withTaskGroup(of: URL?.self) { group in
                var nextIdx = 0
                func submitNext() {
                    guard nextIdx < targets.count else { return }
                    let photo = targets[nextIdx]
                    nextIdx += 1
                    group.addTask {
                        let (params, _, _) = await catalogRef.loadEdits(photoID: photo.id)
                        // The full-size source (1 GB at 60 MP) is released before encoding starts
                        let outImg: ManagedImage? = autoreleasepool {
                            let proc = ManagedImage.load(path: photo.path, maxDim: 0, halfSizeRaw: false)?
                                .process(params: params, applyCrop: true)
                            guard let base = proc else { return nil }
                            if (srScale == 2 || srScale == 4), pc_ai_has_superres_model() != 0 {
                                return base.superResolution(scale: srScale) ?? base
                            }
                            return base
                        }
                        guard let outImg else { return nil }
                        let base = (photo.filename as NSString).deletingPathExtension
                        let dstURL = ExportSettings.uniqueURL(in: dstFolder, base: base, suffix: suffix, ext: ext)
                        let exif = includeMetadata ? photo.exportExif(includeLocation: includeLocation) : nil
                        return outImg.export(to: dstURL.path, options: opts, exif: exif) == PC_OK ? dstURL : nil
                    }
                }

                for _ in 0..<min(maxConcurrent, targets.count) {
                    submitNext()
                }
                while let result = await group.next() {
                    completed += 1
                    if let url = result {
                        okCount += 1
                        exportedURLs.append(url)
                    }
                    let prog = Double(completed) / Double(totalCount)
                    let curIdx = completed
                    await MainActor.run { [weak self] in
                        self?.exportProgress = prog
                        self?.exportCurrentIndex = curIdx
                    }
                    submitNext()
                }
            }
            let finalOK = okCount
            let urls = exportedURLs
            await MainActor.run { [weak self] in
                self?.isExporting = false
                self?.showExportSheet = false
                self?.flashStatus("Exported \(finalOK)/\(totalCount) photo(s)")
                if revealInFinder && !urls.isEmpty {
                    NSWorkspace.shared.activateFileViewerSelecting(urls)
                }
            }
        }
    }

    func flashStatus(_ msg: String) {
        statusMessage = msg
        Task {
            try? await Task.sleep(for: .seconds(3.2))
            if self.statusMessage == msg {
                self.statusMessage = nil
            }
        }
    }

    // MARK: - Pro Tools (Speed Edit, Masks, AI Subject, Point Color, Lens Profile, Virtual Copies, XMP, SuperRes)

    func clearInteractiveCanvasTools() {
        isPickingWB = false
        isPlacingVignetteCenter = false
        isPlacingSunCenter = false
        isDodgeBurnActive = false
        isPaintingMask = false
        isPickingLensFocus = false
        isErasingObjects = false
        isPickingPointColor = false
    }

    func applySpeedEditDelta(_ delta: CGFloat) {
        guard let param = activeSpeedEdit else { return }
        let d = Float(delta)
        speedEditDidChange = true
        updateParams({ p in
            switch param {
            case .exposure:
                p.enabled_tools |= UInt32(PC_TOOL_DEVELOP)
                p.exposure = max(-5, min(5, p.exposure + d * 0.012))
            case .temperature:
                p.enabled_tools |= UInt32(PC_TOOL_DEVELOP)
                p.temperature = max(-100, min(100, p.temperature + d * 0.45))
            case .tint:
                p.enabled_tools |= UInt32(PC_TOOL_DEVELOP)
                p.tint = max(-100, min(100, p.tint + d * 0.45))
            case .contrast:
                p.enabled_tools |= UInt32(PC_TOOL_DEVELOP)
                p.contrast = max(-100, min(100, p.contrast + d * 0.5))
            case .saturation:
                p.enabled_tools |= UInt32(PC_TOOL_COLOR)
                p.saturation = max(-100, min(100, p.saturation + d * 0.5))
            case .vibrance:
                p.enabled_tools |= UInt32(PC_TOOL_COLOR)
                p.vibrance = max(-100, min(100, p.vibrance + d * 0.5))
            case .highlights:
                p.enabled_tools |= UInt32(PC_TOOL_DEVELOP)
                p.highlights = max(-100, min(100, p.highlights + d * 0.5))
            case .shadows:
                p.enabled_tools |= UInt32(PC_TOOL_DEVELOP)
                p.shadows = max(-100, min(100, p.shadows + d * 0.5))
            }
        }, commit: false)
    }

    func addMask(type: Int32) {
        var m = pc_mask_layer_t()
        m.id = UInt32.random(in: 1...UInt32.max)
        m.enabled = 1
        m.type = type
        m.combine_op = Int32(PC_MASK_OP_ADD)
        m.opacity = 100
        m.feather = 45
        m.x0 = 0.5; m.y0 = 0.25
        m.x1 = 0.5; m.y1 = 0.72
        m.rx = 0.32; m.ry = 0.32
        m.range_min = 0.0; m.range_max = 1.0
        m.range_hue = 210; m.range_hue_width = 35
        m.luma_use_base = (type == Int32(PC_MASK_LUMA_RANGE)) ? 1 : 0
        let label: String
        switch type {
        case Int32(PC_MASK_BRUSH): label = "Brush"
        case Int32(PC_MASK_LINEAR): label = "Linear Gradient"
        case Int32(PC_MASK_RADIAL): label = "Radial Gradient"
        case Int32(PC_MASK_LUMA_RANGE): label = "Luminance"
        case Int32(PC_MASK_COLOR_RANGE): label = "Color Range"
        case Int32(PC_MASK_AI_SUBJECT): label = "AI Subject"
        case Int32(PC_MASK_AI_SKY): label = "AI Sky"
        case Int32(PC_MASK_AI_DEPTH): label = "AI Depth"
        default: label = "Mask"
        }
        writeCString("\(label) \(Int(editParams.mask_count) + 1)", to: &m.name)
        var addedIdx: Int?
        updateParams({ p in
            addedIdx = p.addMaskLayer(m)
        }, commit: true)
        if let idx = addedIdx {
            activeMaskIndex = idx
            if type == Int32(PC_MASK_BRUSH) {
                clearInteractiveCanvasTools()
                isPaintingMask = true
            } else if type == Int32(PC_MASK_AI_SUBJECT) {
                computeSubjectMask(for: m.id)
            }
            if showMaskOverlay { refreshMaskOverlay() }
        } else {
            flashStatus("Max \(PC_MAX_MASKS) masks reached")
        }
    }

    func computeSubjectMask(for maskID: UInt32) {
        guard let src = workingProxy ?? interactiveProxy else {
            flashStatus("No image loaded for subject mask")
            return
        }
        let photoID = activePhotoID
        flashStatus("Detecting subject...")
        Task.detached(priority: .userInitiated) { [weak self] in
            let alpha = SubjectMask.detect(in: src)
            SubjectMask.store(alpha, for: maskID)
            await MainActor.run { [weak self] in
                guard let self, self.activePhotoID == photoID else { return }
                self.scheduleRender(interactive: false)
                if self.showMaskOverlay { self.refreshMaskOverlay() }
                self.flashStatus(alpha == nil ? "No foreground subject detected" : "Subject mask ready")
            }
        }
    }

    func applyAutoLayers() {
        guard let full = workingProxy ?? interactiveProxy else {
            flashStatus("No image loaded for auto layers")
            return
        }
        PCHaptics.tap()
        let photoID = activePhotoID
        let iso = activePhoto?.iso ?? 100
        let face = framedPortraitReport?.face
        let paramsSnap = editParams
        flashStatus("Analyzing zones for auto layers...")

        Task.detached(priority: .userInitiated) { [weak self] in
            let aligned = full.applyingGeometry(params: paramsSnap, applyCrop: true) ?? full
            let subjectID = UInt32.random(in: 1...UInt32.max)
            let alpha = SubjectMask.detect(in: full)
            SubjectMask.store(alpha, for: subjectID)

            var nextParams = paramsSnap
            let report = aligned.generateAutoLayers(
                iso: iso,
                subjectMaskID: alpha == nil ? 0 : subjectID,
                face: face,
                params: &nextParams
            )
            let finalParams = nextParams
            let summary = cString(report.summary)
            let added = Int(report.layers_added)

            await MainActor.run { [weak self] in
                guard let self, self.activePhotoID == photoID else { return }
                self.updateParams({ $0 = finalParams }, commit: true)
                if added > 0 {
                    var firstAuto: Int?
                    for i in 0..<Int(self.editParams.mask_count) {
                        if self.editParams.maskLayer(at: i).is_auto != 0 {
                            firstAuto = i
                            break
                        }
                    }
                    self.activeMaskIndex = firstAuto ?? max(0, Int(self.editParams.mask_count) - 1)
                    if self.showMaskOverlay { self.refreshMaskOverlay() }
                    self.flashTriageToast(icon: "wand.and.stars", text: "Auto Layers: \(summary)", colorName: "warm")
                } else {
                    self.flashStatus("Photo already well balanced")
                }
            }
        }
    }

    func refreshMaskOverlay() {
        guard showMaskOverlay,
              let idx = activeMaskIndex,
              idx >= 0, idx < Int(editParams.mask_count),
              let full = workingProxy ?? interactiveProxy else {
            maskOverlayImage = nil
            return
        }
        let paramsSnap = editParams
        let photoID = activePhotoID
        let applyCrop = !isCropToolExpanded
        Task.detached(priority: .userInitiated) { [weak self] in
            var p = paramsSnap
            // Masks belong to the photo as it is shown: rotated, cropped and lens-corrected
            let src = full.applyingGeometry(params: p, applyCrop: applyCrop) ?? full
            if !applyCrop { p.uncrop(photoSize: full.size) }
            var ovPtr: UnsafeMutablePointer<pc_rgba8_t>?
            SubjectMask.prepare(&p, source: full)
            let st = pc_mask_render_overlay(src.ptr, &p, Int32(idx), &ovPtr)
            let cg: CGImage?
            if st == PC_OK, let valid = ovPtr {
                let w = Int(valid.pointee.width), h = Int(valid.pointee.height)
                if w > 0, h > 0, let pixels = valid.pointee.pixels,
                   let prov = CGDataProvider(dataInfo: valid, data: pixels, size: w * h * 4, releaseData: { info, _, _ in
                       if let ptr = info { pc_rgba8_free(ptr.assumingMemoryBound(to: pc_rgba8_t.self)) }
                   }) {
                    let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
                    cg = CGImage(
                        width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                        bytesPerRow: w * 4, space: cs,
                        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                        provider: prov, decode: nil, shouldInterpolate: true, intent: .defaultIntent
                    )
                } else {
                    pc_rgba8_free(valid)
                    cg = nil
                }
            } else {
                cg = nil
            }
            await MainActor.run { [weak self] in
                guard let self, self.activePhotoID == photoID, self.showMaskOverlay else { return }
                self.maskOverlayImage = cg
            }
        }
    }

    func pickPointColor(nx: Float, ny: Float) {
        guard let src = renderedProxyImage ?? workingProxy ?? interactiveProxy,
              let hsl = src.sampleHSL(nx: nx, ny: ny) else { return }
        let slot = max(0, min(Int(PC_MAX_POINT_COLORS) - 1, activePointColorSlot))
        updateParams({ p in
            var pc = p.pointColor(at: slot)
            pc.enabled = 1
            pc.src_h = hsl.h
            pc.src_s = hsl.s
            pc.src_l = hsl.l
            if pc.range < 1 { pc.range = 45 }
            p.setPointColor(pc, at: slot)
            p.enabled_tools |= UInt32(PC_TOOL_POINT_COLOR)
        }, commit: true)
        isPickingPointColor = false
        flashStatus(String(format: "Point Color %d sampled (H %.0f°)", slot + 1, hsl.h))
    }

    func toggleAutoLensProfile(_ enabled: Bool) {
        guard let photo = activePhoto else { return }
        if !enabled {
            updateParams({ p in p.optics_auto_profile = 0 }, commit: true)
            return
        }
        var prof = pc_lens_profile_t()
        // The camera's own data for this shot beats any lens table
        var st = photo.path.withCString { pc_lens_read_embedded_profile($0, &prof) }
        if st != PC_OK || prof.found == 0 {
            st = photo.cameraMake.withCString { mk in
                photo.cameraModel.withCString { md in
                    photo.lensModel.withCString { ln in
                        pc_lens_match_profile_ex(mk, md, ln, photo.focalLength, photo.aperture, &prof)
                    }
                }
            }
        } else {
            writeCString("\(photo.lensModel.isEmpty ? photo.cameraModel : photo.lensModel) · camera data", to: &prof.matched_name)
        }
        if st == PC_OK && prof.found != 0 {
            let name = cString(prof.matched_name)
            updateParams({ p in
                p.enabled_tools |= UInt32(PC_TOOL_DEVELOP)
                p.optics_auto_profile = 1
                p.optics_profile_a = prof.a
                p.optics_profile_b = prof.b
                p.optics_profile_c = prof.c
                p.optics_profile_k1 = prof.k1
                p.optics_profile_k2 = prof.k2
                p.optics_profile_k3 = prof.k3
                p.optics_profile_vr = prof.vr
                p.optics_profile_vb = prof.vb
                writeCString(name, to: &p.optics_profile_name)
            }, commit: true)
            flashStatus("Lens Profile: \(name)")
        } else {
            updateParams({ p in
                p.optics_auto_profile = 0
                writeCString("No matching profile", to: &p.optics_profile_name)
            }, commit: true)
            flashStatus("No lens profile matched for \(photo.lensModel.isEmpty ? photo.cameraModel : photo.lensModel)")
        }
    }

    func createVirtualCopy(for photoID: Int64? = nil) {
        guard let id = photoID ?? activePhotoID else { return }
        flushSave()
        Task { [weak self] in
            guard let self else { return }
            if let newID = await self.catalog.createVirtualCopy(photoID: id) {
                await self.refreshCatalog()
                if let copied = self.photos.first(where: { $0.id == newID }) {
                    self.selectPhoto(copied)
                }
                self.flashStatus("Created virtual copy")
            } else {
                self.flashStatus("Failed to create virtual copy")
            }
        }
    }

    func saveXMPSidecar(for photo: PhotoItem? = nil) {
        guard let target = photo ?? activePhoto else { return }
        flushSave()
        let p = (target.id == activePhotoID) ? editParams : nil
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let params: pc_edit_params_t
            if let p {
                params = p
            } else {
                params = await self.catalog.loadEdits(photoID: target.id).0
            }
            var pp = params
            let st = target.path.withCString { pathPtr in
                pc_xmp_write_sidecar(
                    pathPtr, &pp, Int32(target.rating), Int32(target.flag),
                    target.isFavorite ? 1 : 0,
                    target.hasGPS ? 1 : 0, target.gpsLat, target.gpsLon
                )
            }
            await MainActor.run { [weak self] in
                self?.flashStatus(st == PC_OK ? "Saved XMP sidecar"
                    : st == PC_ERR_UNSUPPORTED ? "The existing .xmp file isn't in a known format, so it was left unchanged"
                    : "Failed to save XMP sidecar")
            }
        }
    }

    func loadXMPSidecar(for photo: PhotoItem? = nil) {
        guard let target = photo ?? activePhoto else { return }
        var p = (target.id == activePhotoID) ? editParams : pc_edit_params_t.makeDefault()
        var rating: Int32 = Int32(target.rating)
        var flag: Int32 = Int32(target.flag)
        var fav: Int32 = target.isFavorite ? 1 : 0
        var hasGPS: Int32 = 0
        var lat: Double = 0, lon: Double = 0
        let st = target.path.withCString { pathPtr in
            pc_xmp_read_sidecar(pathPtr, &p, &rating, &flag, &fav, &hasGPS, &lat, &lon)
        }
        guard st == PC_OK else {
            flashStatus("No XMP sidecar found")
            return
        }
        setRating(Int(rating), for: [target.id])
        setFlag(Int(flag), for: [target.id])
        setFavorite(fav != 0, for: [target.id])
        if target.id == activePhotoID {
            updateParams({ $0 = p }, commit: true)
        } else {
            catalog.saveEdits(photoID: target.id, params: p, presetID: target.activePresetID, presetAmount: target.presetAmount)
        }
        flashStatus("Loaded XMP sidecar")
    }

    func exportSuperResolutionCopy(scale: Int = 2) {
        guard let photo = activePhoto else { return }
        guard pc_ai_has_superres_model() != 0 else {
            flashStatus("Super Resolution model not available")
            return
        }
        isRunningSuperRes = true
        flashStatus("Upscaling \(scale)× with Real-ESRGAN...")
        let paramsSnap = editParams
        Task.detached(priority: .userInitiated) { [weak self] in
            let url: URL? = autoreleasepool {
                guard let proc = ManagedImage.load(path: photo.path, maxDim: 1600, halfSizeRaw: false)?
                        .process(params: paramsSnap, applyCrop: true),
                      let up = proc.superResolution(scale: scale) else { return nil }
                let folder = URL(fileURLWithPath: photo.path).deletingLastPathComponent()
                let base = (photo.filename as NSString).deletingPathExtension
                let dst = ExportSettings.uniqueURL(in: folder, base: base, suffix: "_sr\(scale)x", ext: "jpg")
                let opts = pc_export_options_t(
                    format: Int32(PC_EXPORT_JPEG), quality: 95, bit_depth: 8,
                    resize_mode: Int32(PC_RESIZE_NONE), resize_value: 0, color_space: Int32(PC_CS_SRGB)
                )
                return up.export(to: dst.path, options: opts) == PC_OK ? dst : nil
            }
            await MainActor.run { [weak self] in
                self?.isRunningSuperRes = false
                if let url {
                    self?.flashStatus("Saved \(scale)× copy: \(url.lastPathComponent)")
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } else {
                    self?.flashStatus("Super Resolution failed")
                }
            }
        }
    }
}
