import AppKit
import CPhotoCatCore
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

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

    private var hudHideWork: DispatchWorkItem?
    private var pinchSettleWork: DispatchWorkItem?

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

    static let maxScale: CGFloat = 24.0

    func setZoom(_ targetScale: CGFloat, anchor: CGPoint? = nil, canvasSize: CGSize = .zero, fitSize: CGSize = .zero, fromPinch: Bool = false) {
        let newScale = min(max(targetScale, 1.0), Self.maxScale)
        if newScale <= 1.001 {
            pinchSettleWork?.cancel()
            if transform.scale != 1.0 || transform.offset != .zero {
                transform = ViewportTransform(scale: 1.0, offset: .zero)
            }
            flashHUD()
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
        pinchSettleWork?.cancel()
        transform = ViewportTransform(scale: 1.0, offset: .zero)
        flashHUD()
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
            if self.transform.scale > 1.001 && self.transform.scale < 1.06 {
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

@MainActor
final class AppState: ObservableObject {
    // Workspace
    @Published var mode: WorkspaceMode = .catalog {
        didSet {
            if mode != .catalog {
                if renderedImage == nil || oldValue == .catalog || isCropToolExpanded {
                    scheduleRender()
                }
                let targetMode = mode
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.mode == targetMode else { return }
                    if targetMode == .edit {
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
    @Published var showBeforeAfterSplit = false
    @Published var splitPosition: CGFloat = 0.5
    @Published var holdCompareOriginal = false
    @Published var showClippingOverlay = false {
        didSet {
            if oldValue != showClippingOverlay {
                scheduleRender(interactive: false)
            }
        }
    }
    @Published var showSidebar = true
    @Published var showInspector = true
    @Published var showFilmstrip = true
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

    // Catalog
    @Published var photos: [PhotoItem] = []
    @Published var folders: [FolderItem] = []
    @Published var albums: [AlbumItem] = []
    @Published var counts = SidebarCounts()
    @Published var activeView: LibraryView = .all
    @Published var searchText = ""
    @Published var minRating = 0
    @Published var flagFilter = -2
    @Published var rawOnly = false
    @Published var editedOnly = false
    @Published var sortField: SortField = .added
    @Published var sortDesc = true
    let catalogGrid = CatalogGridLayout()
    var gridCardSize: CGFloat {
        get { catalogGrid.cardSize }
        set { catalogGrid.cardSize = newValue }
    }
    @Published var catalogOriginalAspect: Bool = true
    @Published var thumbnailRevision: Int = 0
    private var didRepairPortraitThumbs = false

    @Published var selectedPhotoIDs: Set<Int64> = []
    @Published var activePhotoID: Int64?
    private var selectionAnchorID: Int64?

    // Editing
    @Published var editParams: pc_edit_params_t = .makeDefault()
    @Published var originalImage: CGImage?
    @Published var renderedImage: CGImage?
    private(set) var renderedProxyImage: ManagedImage?
    @Published var activeFilterWash: FilterWashTransition?
    private var pendingFilterWash: (fromImage: CGImage, direction: Float)?
    private var filterWashCounter: UInt64 = 0
    @Published var histogram = HistogramData()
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
    @Published var filmstripFilter: FilmstripFilter = .all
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
    @Published var hoverPreviewImage: CGImage? = nil
    @Published var hoverPreviewKey: String? = nil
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
    @Published var portraitReport: PortraitReport?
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
    private var lastCommittedParams: pc_edit_params_t = .makeDefault()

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
    private var proxyPhotoID: Int64?
    private let renderQueue = DispatchQueue(label: "com.photocat.render", qos: .userInteractive)
    private let previewQueue = DispatchQueue(label: "com.photocat.presetpreview", qos: .utility)
    private var isRendering = false
    private var renderDirty = false
    private var renderDirtyInteractive = false
    private var highResWorkItem: DispatchWorkItem?
    private var saveWorkItem: DispatchWorkItem?
    private var previewGeneration = 0
    private var rsfnetPreviewRequestedGen = -1
    private var userModifiedDuringLoad = false

    var filmstripPhotos: [PhotoItem] {
        switch filmstripFilter {
        case .all: return photos
        case .picks: return photos.filter { $0.flag == 1 }
        case .rated: return photos.filter { $0.rating >= 3 }
        case .unflagged: return photos.filter { $0.flag == 0 && $0.rating == 0 }
        }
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
        guard autoBootstrap else { return }
        shortcutHints.startMonitoring()
        startSelectionShortcutMonitoring()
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
            await refreshCatalog()
            await refreshPresets()
        }
    }

    // MARK: - Catalog Loading & Filtering

    func refreshCatalog() async {
        let (c, f, a) = await catalog.fetchSidebarData()
        counts = c
        folders = f
        albums = a
        let (locs, trps) = await catalog.fetchLocationsAndTrips()
        locations = locs
        trips = trps
        geoPrototypeCount = await catalog.geoPrototypeCount()
        let (aiCats, aiSum) = await catalog.fetchAIData()
        aiCategories = aiCats
        aiSummary = aiSum
        let items = await catalog.fetchPhotos(
            view: activeView,
            search: searchText,
            minRating: minRating,
            flagFilter: flagFilter,
            rawOnly: rawOnly,
            editedOnly: editedOnly,
            sortField: sortField,
            sortDesc: sortDesc
        )
        photos = items
        let visibleIDs = Set(items.map(\.id))
        selectedPhotoIDs = selectedPhotoIDs.intersection(visibleIDs)
        if let anchor = selectionAnchorID, !visibleIDs.contains(anchor) {
            selectionAnchorID = nil
        }
        if let aid = activePhotoID, !visibleIDs.contains(aid) {
            activePhotoID = items.first?.id
        } else if activePhotoID == nil, let first = items.first {
            activePhotoID = first.id
        }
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

    private func startSelectionShortcutMonitoring() {
        guard selectionKeyMonitor == nil else { return }
        selectionKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
            guard mods == .command else { return event }

            let keyCode = event.keyCode
            let chars = event.charactersIgnoringModifiers?.lowercased()
            let isSelectAll = (keyCode == 0) || (chars == "a")
            let isDeselectAll = (keyCode == 2) || (chars == "d")
            guard isSelectAll || isDeselectAll else { return event }

            let consumed = MainActor.assumeIsolated { () -> Bool in
                guard let self,
                      !self.hasModalOverlay,
                      !Self.hasNonEmptyEditableTextFocus(NSApp?.keyWindow?.firstResponder) else {
                    return false
                }
                if isSelectAll {
                    self.shortcutHints.handleKeyDown()
                    self.resignTextFocus()
                    self.selectAllPhotos()
                    return true
                }
                if isDeselectAll, !self.selectedPhotoIDs.isEmpty {
                    self.shortcutHints.handleKeyDown()
                    self.resignTextFocus()
                    self.deselectAllPhotos()
                    return true
                }
                return false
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
        importTask?.cancel()
        isImporting = true
        importProcessed = 0
        importTotal = 0
        importCurrentFile = "Scanning files..."

        let thumbDir = catalog.thumbDirURL.path
        let catalogRef = catalog

        importTask = Task { [weak self] in
            let expandedPaths: [String] = await Task.detached(priority: .userInitiated) {
                Self.expandImportURLs(urls)
            }.value

            guard let self, !Task.isCancelled else { return }
            guard !expandedPaths.isEmpty else {
                self.isImporting = false
                self.flashStatus("No supported image or RAW files found")
                return
            }

            self.importTotal = expandedPaths.count
            self.importProcessed = 0

            let maxConcurrent = 4
            var nextIdx = 0
            var importedCount = 0
            var processedCount = 0
            var lastRefresh = Date.distantPast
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
                        if await catalogRef.upsertPrepared(path: path, exif: exif, thumbPath: thumbPath) != nil {
                            importedCount += 1
                            refreshedSinceLast += 1
                        }
                    }

                    self.importProcessed = processedCount
                    self.importCurrentFile = name

                    let now = Date()
                    if refreshedSinceLast >= 6 || now.timeIntervalSince(lastRefresh) >= 0.4 {
                        lastRefresh = now
                        refreshedSinceLast = 0
                        await self.refreshCatalog()
                        if let first = self.photos.first, self.workingProxy == nil {
                            self.selectPhoto(first)
                        }
                    }

                    addNext()
                }
            }

            self.isImporting = false
            self.importCurrentFile = ""
            await self.refreshCatalog()
            if let first = self.photos.first, self.workingProxy == nil {
                self.selectPhoto(first)
            }
            if !Task.isCancelled {
                self.flashStatus("Imported \(importedCount) photo(s)")
            }
        }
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
        if !undoStack.isEmpty { undoStack.removeAll() }
        if !redoStack.isEmpty { redoStack.removeAll() }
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
                editParams = savedParams
                lastCommittedParams = savedParams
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
                if isCatalogBrowse {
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

    private func scheduleRawUpgradeIfNeeded(for photo: PhotoItem) {
        guard photo.isRaw, self.mode != .catalog, fullRawLoadedPhotoID != photo.id else { return }
        let photoID = photo.id
        let path = photo.path
        let gen = previewGeneration
        rawUpgradeTask?.cancel()
        rawUpgradeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard let self, !Task.isCancelled, self.activePhotoID == photoID, self.previewGeneration == gen else { return }
            let hq: (ManagedImage, ManagedImage, ManagedImage, CGImage?)? =
                await Task.detached(priority: .utility) {
                    guard let full = ManagedImage.load(path: path, maxDim: 1800, halfSizeRaw: true) else {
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
            self.rsfnetPreviewRequestedGen = -1
            if self.mode == .edit {
                self.generateRSFNetPreviewsIfNeeded()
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
        guard let report = portraitReport else { return }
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
        guard let report = portraitReport else { return }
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
        guard let report = portraitReport, !report.suggestions.isEmpty else { return }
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

                    if let c = consensus {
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
                } else if let pred = outcome.1 {
                    lat = pred.lat; lon = pred.lon; src = 2; conf = pred.confidence
                } else {
                    self?.flashStatus("Could not predict location")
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

    nonisolated private static func computeGeoConsensus(_ preds: [GeoPrediction]) -> (lat: Double, lon: Double, confidence: Float)? {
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
        let boostConf = min(0.98, max(0.15, avgConf * 1.12))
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
        let photoID = proxyPhotoID

        renderQueue.async { [weak self] in
            let processed = targetProxy.process(params: paramsSnapshot, applyCrop: applyCrop)
            let cg = processed?.toCGImage(showClipping: clipping, showFocusMask: focusMask)
            let hist = interactive ? nil : processed?.computeHistogram()
            DispatchQueue.main.async {
                guard let self else { return }
                self.isRendering = false
                if self.proxyPhotoID == photoID {
                    if let cg {
                        self.renderedImage = cg
                        if !interactive {
                            self.renderedProxyImage = processed
                            self.zoomTiles.invalidateEdits(isInteractive: false, proxyRendered: processed, params: paramsSnapshot)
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

    func updateParams(_ mutate: (inout pc_edit_params_t) -> Void, commit: Bool = false) {
        endHoverPreview()
        hoverPreviewCache.removeAll()
        userModifiedDuringLoad = true
        mutate(&editParams)
        scheduleRender(interactive: !commit)
        if commit {
            commitUndoSnapshot()
        } else {
            scheduleSave()
        }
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

    func commitUndoSnapshot() {
        if !paramsRoughlyEqual(lastCommittedParams, editParams) {
            undoStack.append(lastCommittedParams)
            if undoStack.count > 40 { undoStack.removeFirst() }
            redoStack.removeAll()
            lastCommittedParams = editParams
        }
        scheduleSave()
    }

    func undo() {
        guard let prev = undoStack.popLast() else { return }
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

    private func describeEditStep(from prev: pc_edit_params_t, to cur: pc_edit_params_t) -> String {
        if cur.isIdentity { return "Reset" }

        if prev.lut_builtin_id != cur.lut_builtin_id || cString(prev.lut_path) != cString(cur.lut_path) {
            if cur.lut_builtin_id > 0, let name = pc_lut_builtin_name(cur.lut_builtin_id) {
                return String(cString: name)
            }
            return "Mood"
        }

        // Detect single Develop slider change for concise label
        var devChanges: [String] = []
        if abs(prev.exposure - cur.exposure) > 0.005 { devChanges.append(String(format: "Exposure %+.2f", cur.exposure)) }
        if abs(prev.contrast - cur.contrast) > 0.05 { devChanges.append(String(format: "Contrast %+.0f", cur.contrast)) }
        if abs(prev.highlights - cur.highlights) > 0.05 { devChanges.append(String(format: "Highlights %+.0f", cur.highlights)) }
        if abs(prev.shadows - cur.shadows) > 0.05 { devChanges.append(String(format: "Shadows %+.0f", cur.shadows)) }
        if abs(prev.whites - cur.whites) > 0.05 { devChanges.append(String(format: "Whites %+.0f", cur.whites)) }
        if abs(prev.blacks - cur.blacks) > 0.05 { devChanges.append(String(format: "Blacks %+.0f", cur.blacks)) }
        if abs(prev.temperature - cur.temperature) > 0.05 { devChanges.append(String(format: "Temp %+.0f", cur.temperature)) }
        if abs(prev.tint - cur.tint) > 0.05 { devChanges.append(String(format: "Tint %+.0f", cur.tint)) }

        var changedTools: [String] = []
        if !devChanges.isEmpty { changedTools.append(devChanges.count == 1 ? devChanges[0] : "Develop") }
        if abs(prev.crop_x - cur.crop_x) > 0.002 || abs(prev.crop_y - cur.crop_y) > 0.002 ||
            abs(prev.crop_w - cur.crop_w) > 0.002 || abs(prev.crop_h - cur.crop_h) > 0.002 ||
            abs(prev.straighten - cur.straighten) > 0.05 || prev.rotate_steps != cur.rotate_steps ||
            prev.flip_h != cur.flip_h || prev.flip_v != cur.flip_v {
            changedTools.append("Crop")
        }
        if abs(prev.structure_amount - cur.structure_amount) > 0.05 || abs(prev.structure_boost - cur.structure_boost) > 0.05 {
            changedTools.append("Structure")
        }
        if abs(prev.saturation - cur.saturation) > 0.05 || abs(prev.vibrance - cur.vibrance) > 0.05 ||
            abs(prev.remove_color_cast - cur.remove_color_cast) > 0.05 {
            changedTools.append("Color")
        }
        if prev.bw_enabled != cur.bw_enabled { changedTools.append("B&W") }
        if abs(prev.details_small - cur.details_small) > 0.05 || abs(prev.details_medium - cur.details_medium) > 0.05 ||
            abs(prev.details_large - cur.details_large) > 0.05 || abs(prev.sharpen_amount - cur.sharpen_amount) > 0.05 {
            changedTools.append("Details")
        }
        if abs(prev.denoise_luma - cur.denoise_luma) > 0.05 || abs(prev.denoise_color - cur.denoise_color) > 0.05 {
            changedTools.append("Denoise")
        }
        if abs(prev.dehaze - cur.dehaze) > 0.05 || abs(prev.golden_hour - cur.golden_hour) > 0.05 ||
            abs(prev.foliage_enhancer - cur.foliage_enhancer) > 0.05 {
            changedTools.append("Landscape")
        }
        if abs(prev.vignette_amount - cur.vignette_amount) > 0.05 { changedTools.append("Vignette") }
        if abs(prev.sun_amount - cur.sun_amount) > 0.05 { changedTools.append("Sunrays") }
        if abs(prev.dramatic_amount - cur.dramatic_amount) > 0.05 { changedTools.append("Dramatic") }
        if abs(prev.lut_amount - cur.lut_amount) > 0.05 { changedTools.append("Mood") }
        if abs(prev.toning_highlights_sat - cur.toning_highlights_sat) > 0.05 || abs(prev.toning_shadows_sat - cur.toning_shadows_sat) > 0.05 {
            changedTools.append("Toning")
        }
        if abs(prev.matte_amount - cur.matte_amount) > 0.05 { changedTools.append("Matte") }
        if abs(prev.glow_amount - cur.glow_amount) > 0.05 { changedTools.append("Glow") }
        if abs(prev.grain_amount - cur.grain_amount) > 0.05 { changedTools.append("Grain") }
        if abs(prev.atmosphere_amount - cur.atmosphere_amount) > 0.05 { changedTools.append("Atmosphere") }
        if abs(prev.highkey_amount - cur.highkey_amount) > 0.05 { changedTools.append("High Key") }
        if abs(prev.relight_near - cur.relight_near) > 0.05 || abs(prev.relight_far - cur.relight_far) > 0.05 {
            changedTools.append("Relight")
        }
        if abs(prev.sc_highlights - cur.sc_highlights) > 0.05 || abs(prev.sc_midtones - cur.sc_midtones) > 0.05 ||
            abs(prev.sc_shadows - cur.sc_shadows) > 0.05 {
            changedTools.append("Supercontrast")
        }
        if abs(prev.ch_brilliance - cur.ch_brilliance) > 0.05 || abs(prev.ch_warmth - cur.ch_warmth) > 0.05 {
            changedTools.append("Color Harmony")
        }
        if prev.dodge_burn_count != cur.dodge_burn_count { changedTools.append("Dodge & Burn") }
        if prev.rsfnet_style != cur.rsfnet_style || abs(prev.rsfnet_amount - cur.rsfnet_amount) > 0.5 {
            if let st = RSFNetStyle(rawValue: cur.rsfnet_style), cur.rsfnet_amount > 0.01 {
                changedTools.append("RSFNet \(st.title)")
            } else {
                changedTools.append("RSFNet Off")
            }
        }

        if changedTools.isEmpty { return "Edit" }
        if changedTools.count == 1 { return changedTools[0] }
        if changedTools.count == 2 { return "\(changedTools[0]), \(changedTools[1])" }
        return activePresetID != 0 ? activePresetName : "Multiple (\(changedTools.count))"
    }

    func copyAdjustments() {
        clipboardParams = editParams
        flashStatus("Adjustments copied")
    }

    func pasteAdjustments(toSelectedInCatalog: Bool = false, mask: EditSyncMask = .defaultPaste) {
        guard let clip = clipboardParams else { return }
        if toSelectedInCatalog && !selectedPhotoIDs.isEmpty {
            let targets = selectedPhotoIDs
            let catalogRef = catalog
            Task.detached(priority: .userInitiated) { [weak self] in
                for id in targets {
                    let (existing, _, _) = await catalogRef.loadEdits(photoID: id)
                    let merged = existing.applying(from: clip, mask: mask)
                    catalogRef.saveEdits(photoID: id, params: merged, presetID: 0, presetAmount: 1.0)
                }
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    Task { await self.refreshCatalog() }
                    self.flashStatus("Applied adjustments to \(targets.count) photo(s)")
                }
            }
        }
        if activePhotoID != nil {
            editParams = editParams.applying(from: clip, mask: mask)
            activePresetID = 0
            activePresetBase = nil
            presetAmount = 1.0
            scheduleRender()
            commitUndoSnapshot()
        }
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
        let sourceParams = editParams
        let sourceLuma = max(0.05, sceneAnalysis?.meanLuma ?? 0.42)
        let catalogRef = catalog
        let cachedMap = previewCache.mapValues { $0.scene.meanLuma }
        isSyncingEdits = true

        Task.detached(priority: .userInitiated) { [weak self] in
            var syncedCount = 0
            for item in targetItems {
                let (existing, _, _) = await catalogRef.loadEdits(photoID: item.id)
                var merged = existing.applying(from: sourceParams, mask: mask)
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
        let params = editParams
        let pid = activePresetID
        let amt = presetAmount
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.catalog.saveEdits(photoID: id, params: params, presetID: pid, presetAmount: amt)
            if let idx = self.photos.firstIndex(where: { $0.id == id }) {
                self.photos[idx].isEdited = !params.isIdentity
            }
        }
        saveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
    }

    private func flushSave() {
        saveWorkItem?.cancel()
        guard let id = activePhotoID, proxyPhotoID == id else { return }
        catalog.saveEdits(photoID: id, params: editParams, presetID: activePresetID, presetAmount: presetAmount)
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
        guard hasRSFNet, let thumb = presetProxy else { return }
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
                let cg = srgbThumb.process(params: p, applyCrop: false)?.toCGImage()
                let fitted = AIEngine.estimateRetouchSliders(image: srgbThumb, style: style.rawValue)
                if Task.isCancelled { return }
                await MainActor.run { [weak self] in
                    guard let self, self.previewGeneration == gen else { return }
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
        guard let thumb = presetProxy else { return }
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
                              let cg = thumb.process(params: preset.params, applyCrop: false)?.toCGImage() else {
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
                guard let self, self.previewGeneration == gen else { return }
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

    func applyRSFNet(_ style: RSFNetStyle?, amount: Float = 100) {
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
                updateParams({ $0 = restored }, commit: true)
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
                }, commit: true)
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
            }, commit: true)
            flashTriageToast(icon: "wand.and.stars", text: style.title, colorName: "warm")
            return
        }

        guard let src = presetProxy ?? workingProxy else {
            if !wasHovered { armFilterWash(direction: 1.0) }
            updateParams({ p in
                p.rsfnet_style = style.rawValue
                p.rsfnet_amount = clampedAmt
                p.enabled_tools |= UInt32(PC_TOOL_AI_RETOUCH)
            }, commit: true)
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
                }, commit: true)
                self.flashTriageToast(icon: "wand.and.stars", text: style.title, colorName: "warm")
            }
        }
    }

    func runVLMRetouch(prompt: String? = nil) {
        guard let workImg = workingProxy ?? interactiveProxy, let photo = activePhoto else { return }
        guard VLMRetouchWorker.shared.isInstalled else {
            flashStatus("Local VLM runtime (.vlm_venv) not installed")
            return
        }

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
            // Export <=512px JPEG to temp file off-main-thread
            let tmpPath: String? = await Task.detached(priority: .userInitiated) {
                let small = workImg.resized(maxDim: 512) ?? workImg
                let tmpURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("pc_vlm_\(UUID().uuidString).jpg")
                let opts = pc_export_options_t(
                    format: Int32(PC_EXPORT_JPEG),
                    quality: 90,
                    bit_depth: 8,
                    resize_mode: Int32(PC_RESIZE_NONE),
                    resize_value: 0,
                    color_space: Int32(PC_CS_SRGB)
                )
                return small.export(to: tmpURL.path, options: opts) == PC_OK ? tmpURL.path : nil
            }.value

            guard let self, !Task.isCancelled, self.activePhotoID == photoID, self.previewGeneration == gen else {
                if let tmpPath { try? FileManager.default.removeItem(atPath: tmpPath) }
                return
            }
            guard let tmpPath else {
                self.isRunningVLM = false
                self.vlmStatusText = ""
                self.flashStatus("Failed to export preview for VLM")
                return
            }
            defer { try? FileManager.default.removeItem(atPath: tmpPath) }

            do {
                let plan = try await VLMRetouchWorker.shared.analyze(
                    imagePath: tmpPath,
                    userPrompt: goal,
                    telemetry: telemetry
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
                self.flashStatus("VLM error: \(error.localizedDescription)")
            }
        }
    }

    func applyAIAuto() {
        if hasRSFNet {
            applyRSFNet(.ppr10kA, amount: 100)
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
        var base = pc_edit_params_t.makeDefault()
        base.crop_x = editParams.crop_x
        base.crop_y = editParams.crop_y
        base.crop_w = editParams.crop_w
        base.crop_h = editParams.crop_h
        base.straighten = editParams.straighten
        base.rotate_steps = editParams.rotate_steps
        base.flip_h = editParams.flip_h
        base.flip_v = editParams.flip_v
        return base
    }

    func applyPreset(_ preset: PresetItem, amount: Float? = nil, washDirection: Float = 1.0) {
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
        commitUndoSnapshot()
    }

    func applyPresetToPhotos(_ preset: PresetItem, photoIDs: Set<Int64>) {
        for id in photoIDs {
            catalog.saveEdits(photoID: id, params: preset.params, presetID: preset.id, presetAmount: 1.0)
        }
        if let aid = activePhotoID, photoIDs.contains(aid) {
            applyPreset(preset, amount: 1.0)
        }
        Task { await refreshCatalog() }
        flashStatus("Applied '\(preset.name)' to \(photoIDs.count) photo(s)")
    }

    func setPresetAmount(_ amount: Float, commit: Bool) {
        userModifiedDuringLoad = true
        presetAmount = min(max(amount, 0), 1)
        guard let target = activePresetBase else { return }
        editParams = neutralPreservingGeometry().blended(with: target, amount: presetAmount)
        scheduleRender(interactive: !commit)
        if commit {
            commitUndoSnapshot()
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
            var rec = pc_preset_record_t()
            let st = url.path.withCString { pc_preset_import_file($0, &rec) }
            if st == PC_OK {
                saveCustomPreset(
                    name: cString(rec.name),
                    category: cString(rec.category),
                    tags: cString(rec.tags),
                    description: cString(rec.description)
                )
            } else {
                flashStatus("Could not import preset file")
            }
        }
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
        let targets = ids ?? (activePhotoID.map { [$0] } ?? [])
        for id in targets {
            catalog.setRating(photoID: id, rating: rating)
            if let idx = photos.firstIndex(where: { $0.id == id }) {
                photos[idx].rating = rating
            }
        }
        if ids == nil && mode != .catalog && !targets.isEmpty {
            let stars = rating > 0 ? String(repeating: "★", count: rating) + String(repeating: "☆", count: 5 - rating) : "No Rating"
            flashTriageToast(icon: rating > 0 ? "star.fill" : "star", text: stars, colorName: "amber")
            if autoAdvanceCulling {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                    self?.navigatePhoto(delta: 1)
                }
            }
        }
    }

    func setFlag(_ flag: Int, for ids: Set<Int64>? = nil) {
        let targets = ids ?? (activePhotoID.map { [$0] } ?? [])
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
        if ids == nil && mode != .catalog && !targets.isEmpty {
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
        }
    }

    func toggleFavorite(for photoID: Int64? = nil) {
        guard let id = photoID ?? activePhotoID,
              let idx = photos.firstIndex(where: { $0.id == id }) else { return }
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
        let catalogRef = catalog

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

            var okCount = 0
            var exportedURLs: [URL] = []
            for (index, photo) in targets.enumerated() {
                let (params, _, _) = await catalogRef.loadEdits(photoID: photo.id)
                if let src = ManagedImage.load(path: photo.path, maxDim: 0, halfSizeRaw: false),
                   let outImg = src.process(params: params, applyCrop: true) {
                    let base = (photo.filename as NSString).deletingPathExtension
                    let dstURL = dstFolder.appendingPathComponent("\(base)\(suffix).\(ext)")
                    if outImg.export(to: dstURL.path, options: opts) == PC_OK {
                        okCount += 1
                        exportedURLs.append(dstURL)
                    }
                }
                let prog = Double(index + 1) / Double(totalCount)
                let curIdx = index + 1
                await MainActor.run { [weak self] in
                    self?.exportProgress = prog
                    self?.exportCurrentIndex = curIdx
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
}
