import AppKit
import CPhotoCatCore
import QuartzCore
import SwiftUI

/// Zero-overhead GPU-backed CALayer view for smooth 60fps CGImage updates during slider drags.
struct CALayerImageView: NSViewRepresentable {
    let image: CGImage?
    var nearestMagnification: Bool = false
    var hdrEnabled: Bool = false

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.contentsGravity = .resizeAspect
        view.layer?.backgroundColor = NSColor.clear.cgColor
        view.layer?.minificationFilter = .linear
        view.layer?.magnificationFilter = nearestMagnification ? .nearest : .linear
        view.layer?.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
        view.layer?.wantsExtendedDynamicRangeContent = hdrEnabled
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let targetFilter: CALayerContentsFilter = nearestMagnification ? .nearest : .linear
        let backing = nsView.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let contentsChanged = (nsView.layer?.contents as AnyObject?) !== (image as AnyObject?)
        let filterChanged = nsView.layer?.magnificationFilter != targetFilter
        let hdrChanged = nsView.layer?.wantsExtendedDynamicRangeContent != hdrEnabled
        let scaleChanged = nsView.layer.map { abs($0.contentsScale - backing) > 0.01 } ?? false
        guard contentsChanged || filterChanged || hdrChanged || scaleChanged else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if contentsChanged { nsView.layer?.contents = image }
        if filterChanged { nsView.layer?.magnificationFilter = targetFilter }
        if hdrChanged { nsView.layer?.wantsExtendedDynamicRangeContent = hdrEnabled }
        if scaleChanged { nsView.layer?.contentsScale = backing }
        CATransaction.commit()
    }
}

struct PhotoCanvasView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var viewport: CanvasViewport
    @ObservedObject var displayStore: RenderDisplayStore
    @State private var dragStartOffset: CGSize?
    @State private var isHoveringCanvas = false
    @State private var isHoveringSplitHandle = false
    @State private var isDraggingSplitHandle = false
    @State private var isHoveringMiniMap = false
    @State private var isDraggingMiniMap = false
    @State private var zoomModifierHint: Int = 0
    @State private var swipeOffset: CGFloat = 0
    @State private var swipeDirectionHint: Int = 0
    @State private var activeFaceIndex: Int = 0
    @State private var wasAtPanEdge: Bool = false

    private func resolvedCanvasCursor(hasImage: Bool) -> CanvasCursorKind {
        if !isHoveringCanvas && dragStartOffset == nil && !isDraggingSplitHandle && !isDraggingMiniMap {
            return .arrow
        }
        if isDraggingSplitHandle || isHoveringSplitHandle { return .resizeLeftRight }
        if isDraggingMiniMap { return .closedHand }
        if isHoveringMiniMap { return .openHand }
        if hasScreenSpaceBrushOrPicker { return .crosshair }
        if state.activeSpeedEdit != nil { return .resizeLeftRight }
        if state.isPlacingVignetteCenter || state.isPlacingSunCenter { return .crosshair }
        if state.isCropToolExpanded { return .crosshair }
        if viewport.activeZoomDirection > 0 { return .zoomIn }
        if viewport.activeZoomDirection < 0 { return .zoomOut }
        if dragStartOffset != nil || abs(swipeOffset) > 4 { return .closedHand }
        if zoomModifierHint > 0 { return .zoomIn }
        if zoomModifierHint < 0 { return .zoomOut }
        if viewport.scale > 1.01 { return .zoomOut }
        if hasImage { return .zoomIn }
        return .arrow
    }

    private func handleLoupeClick(at location: CGPoint, canvasSize: CGSize, fitSize: CGSize) {
        guard !hasInteractiveOverlay else { return }
        PCHaptics.alignment()
        if !viewport.isFit {
            activeFaceIndex = 0
        }
        withAnimation(.easeInOut(duration: 0.18)) {
            viewport.toggleLoupeZoom(anchor: location, canvasSize: canvasSize, fitSize: fitSize)
        }
    }

    private func syncCanvasCursor(hasImage: Bool) {
        let kind = resolvedCanvasCursor(hasImage: hasImage)
        let dragging = dragStartOffset != nil || abs(swipeOffset) > 4 || isDraggingSplitHandle || isDraggingMiniMap
        CanvasCursorManager.set(kind, forceDuringDrag: dragging)
    }

    private func zoomToNextFace(canvasSize: CGSize, fitSize: CGSize) {
        guard let faces = state.framedPortraitReport?.visibleFaces, !faces.isEmpty else { return }
        PCHaptics.alignment()
        if viewport.scale > 1.2 && activeFaceIndex >= faces.count {
            activeFaceIndex = 0
            viewport.resetZoom()
            return
        }
        let idx = activeFaceIndex % faces.count
        let f = faces[idx]
        let rect = CGRect(x: CGFloat(f.fx), y: CGFloat(f.fy), width: CGFloat(f.fw), height: CGFloat(f.fh))
        viewport.zoomToNormalizedRect(rect, fillFraction: 0.48, canvasSize: canvasSize, fitSize: fitSize)
        activeFaceIndex = idx + 1
    }

    private var hasInteractiveOverlay: Bool {
        state.mode == .edit && (
            state.isCropToolExpanded ||
            state.isPlacingVignetteCenter ||
            state.isPlacingSunCenter ||
            state.isDodgeBurnActive ||
            state.isPickingWB ||
            state.isPaintingMask ||
            state.isPickingLensFocus ||
            state.isErasingObjects ||
            state.isPickingPointColor ||
            state.activeSpeedEdit != nil
        )
    }

    private var hasScreenSpaceBrushOrPicker: Bool {
        state.mode == .edit && (
            state.isErasingObjects ||
            (state.isPaintingMask && state.activeMaskIndex != nil) ||
            state.isDodgeBurnActive ||
            state.isPickingWB ||
            state.isPickingLensFocus ||
            state.isPickingPointColor
        )
    }

    private var activeToolBanner: (icon: String, text: String, onDone: () -> Void)? {
        guard state.mode == .edit else { return nil }
        if let se = state.activeSpeedEdit {
            return ("slider.horizontal.3", "\(se.keyLabel) · \(se.rawValue)  \(se.formattedValue(from: state.editParams))", { state.activeSpeedEdit = nil })
        }
        if state.isPickingPointColor {
            return ("eyedropper", "Point Color", { state.isPickingPointColor = false })
        }
        if state.isPickingLensFocus {
            return ("scope", "Lens Focus Point", { state.isPickingLensFocus = false })
        }
        if state.isErasingObjects {
            return ("eraser", "GenErase · \(Int(state.eraseBrushSize.rounded()))px · [ / ]", { state.isErasingObjects = false })
        }
        if state.isPaintingMask {
            return ("paintbrush", "\(state.maskBrushErase ? "Mask Erase" : "Mask Paint") · \(Int(state.maskBrushSize.rounded()))px · [ / ]", { state.isPaintingMask = false })
        }
        if state.isPickingWB {
            return ("eyedropper", "White Balance", { state.isPickingWB = false })
        }
        if state.isCropToolExpanded {
            return ("crop", "Crop", { state.isCropToolExpanded = false })
        }
        if state.isPlacingVignetteCenter {
            return ("plus.viewfinder", "Vignette Center", { state.isPlacingVignetteCenter = false })
        }
        if state.isPlacingSunCenter {
            return ("sun.max.fill", "Sun Center", { state.isPlacingSunCenter = false })
        }
        if state.isDodgeBurnActive {
            let label = state.dodgeBurnMode == 0 ? "Lighten" : (state.dodgeBurnMode == 1 ? "Darken" : "Erase")
            return ("paintbrush.pointed", "Dodge & Burn · \(label) · \(Int(state.dodgeBurnBrushSize.rounded()))px · [ / ]", { state.isDodgeBurnActive = false })
        }
        return nil
    }

    var body: some View {
        GeometryReader { geo in
            let displayCG: CGImage? = {
                if displayStore.holdCompareOriginal { return displayStore.originalImage ?? displayStore.renderedImage }
                return displayStore.hoverPreviewImage ?? displayStore.renderedImage
            }()
            let imgAspect: CGFloat = {
                guard let cg = displayCG else { return 1.5 }
                return CGFloat(cg.width) / max(1, CGFloat(cg.height))
            }()
            let fitSize = computeFitSize(container: geo.size, aspect: imgAspect)
            let effectiveOffset = viewport.scale > 1.001 ? viewport.offset : CGSize(width: swipeOffset, height: 0)
            let navList = state.filmstripPhotos.isEmpty ? state.photos : state.filmstripPhotos
            let activeIdx = state.activePhotoID.flatMap { id in navList.firstIndex(where: { $0.id == id }) }
            let canPrev = (activeIdx ?? 0) > 0
            let canNext = activeIdx.map { $0 + 1 < navList.count } ?? false

            ZStack {
                PCTheme.canvasBg
                    .contentShape(Rectangle())
                    .onTapGesture(count: 1, coordinateSpace: .named("PhotoCanvasSpace")) { location in
                        guard displayCG != nil else { return }
                        handleLoupeClick(at: location, canvasSize: geo.size, fitSize: fitSize)
                    }

                if let displayCG {
                    // 1. Base rendered proxy image (GPU CALayer scaled by viewport)
                    CALayerImageView(image: displayCG, nearestMagnification: viewport.scale > 2.5, hdrEnabled: state.hdrDisplayEnabled)
                        .frame(width: fitSize.width, height: fitSize.height)
                        .background(
                            Rectangle()
                                .fill(PCTheme.stageBg)
                                .shadow(color: .black.opacity(0.55), radius: 18, y: 6)
                                .opacity(viewport.scale <= 1.05 ? 1 : 0)
                        )
                        .scaleEffect(viewport.scale, anchor: .center)
                        .offset(effectiveOffset)

                    // 2. Native Retina screen-space HD ROI overlay (OUTSIDE .scaleEffect to eliminate raster blur!)
                    if !displayStore.holdCompareOriginal && !state.showBeforeAfterSplit && !state.isCropToolExpanded && displayStore.hoverPreviewImage == nil {
                        ZoomTileCanvasBridge(
                            tileStore: state.zoomTiles,
                            viewport: viewport,
                            canvasSize: geo.size,
                            fitSize: fitSize,
                            proxyRendered: state.renderedProxyImage,
                            params: state.editParams,
                            applyCrop: !state.isCropToolExpanded,
                            showClipping: state.showClippingOverlay,
                            showFocusMask: state.showFocusMask,
                            hasImage: displayStore.renderedImage != nil
                        )
                        .frame(width: geo.size.width, height: geo.size.height)
                        .allowsHitTesting(false)
                    }

                    // 3. Interactive overlays & gestures layer (aligned 1:1 with base proxy transform)
                    ZStack {
                        // Per-pixel Metal filter wash overlay when a preset/AI look is applied
                        if let wash = displayStore.activeFilterWash,
                           !state.showBeforeAfterSplit,
                           !displayStore.holdCompareOriginal,
                           displayStore.hoverPreviewImage == nil {
                            FilterWashOverlayView(transition: wash) { finishedID in
                                state.clearFilterWash(matching: finishedID)
                            }
                            .frame(width: fitSize.width, height: fitSize.height)
                            .allowsHitTesting(false)
                        }

                        // Before / After split curtain mask (stays in zoomed space for exact pixel alignment)
                        if state.showBeforeAfterSplit && !displayStore.holdCompareOriginal, let orig = displayStore.originalImage {
                            let splitX = fitSize.width * state.splitPosition
                            CALayerImageView(image: orig, nearestMagnification: viewport.scale > 2.5)
                                .frame(width: fitSize.width, height: fitSize.height)
                                .mask(
                                    HStack(spacing: 0) {
                                        Rectangle().frame(width: max(0, splitX))
                                        Spacer(minLength: 0)
                                    }
                                )
                        }

                        // Interactive Crop overlay when Crop tool is expanded in Edit mode
                        if state.mode == .edit && state.isCropToolExpanded {
                            CropOverlayView(frameSize: fitSize, zoomScale: viewport.scale)
                        }

                        // Interactive Vignette Subject center crosshair
                        if state.mode == .edit && state.isPlacingVignetteCenter {
                            CenterCrosshairOverlay(
                                frameSize: fitSize,
                                zoomScale: viewport.scale,
                                nx: Binding(
                                    get: { Double(state.editParams.vignette_center_x) },
                                    set: { val in state.updateParams { $0.vignette_center_x = Float(val) } }
                                ),
                                ny: Binding(
                                    get: { Double(state.editParams.vignette_center_y) },
                                    set: { val in state.updateParams { $0.vignette_center_y = Float(val) } }
                                ),
                                color: .white,
                                icon: "plus",
                                onCommit: { state.commitUndoSnapshot() }
                            )
                        }

                        // Interactive Sunrays center handle
                        if state.mode == .edit && state.isPlacingSunCenter {
                            CenterCrosshairOverlay(
                                frameSize: fitSize,
                                zoomScale: viewport.scale,
                                nx: Binding(
                                    get: { Double(state.editParams.sun_center_x) },
                                    set: { val in state.updateParams { $0.sun_center_x = Float(val) } }
                                ),
                                ny: Binding(
                                    get: { Double(state.editParams.sun_center_y) },
                                    set: { val in state.updateParams { $0.sun_center_y = Float(val) } }
                                ),
                                color: PCTheme.accentWarm,
                                icon: "sun.max.fill",
                                onCommit: { state.commitUndoSnapshot() }
                            )
                        }

                        // Red rubylith overlay for active local mask
                        if state.mode == .edit && state.showMaskOverlay, let ov = state.maskOverlayImage {
                            CALayerImageView(image: ov, nearestMagnification: false)
                                .frame(width: fitSize.width, height: fitSize.height)
                                .allowsHitTesting(false)
                        }

                        // Speed Edit drag surface (Capture One style: hold key + drag horizontally)
                        if state.mode == .edit && state.activeSpeedEdit != nil {
                            SpeedEditDragOverlay { delta in
                                state.applySpeedEditDelta(delta)
                            }
                            .frame(width: fitSize.width, height: fitSize.height)
                        }
                    }
                    .frame(width: fitSize.width, height: fitSize.height)
                    .contentShape(Rectangle())
                    .scaleEffect(viewport.scale, anchor: .center)
                    .offset(effectiveOffset)
                    .gesture(
                        DragGesture(coordinateSpace: .named("PhotoCanvasSpace"))
                            .onChanged { g in
                                guard !hasInteractiveOverlay else { return }
                                if viewport.scale > 1.01 {
                                    let base = dragStartOffset ?? viewport.offset
                                    dragStartOffset = base
                                    let raw = CGSize(
                                        width: base.width + g.translation.width,
                                        height: base.height + g.translation.height
                                    )
                                    viewport.offset = viewport.clampPanOffset(
                                        raw, scale: viewport.scale, canvasSize: geo.size, fitSize: fitSize
                                    )
                                } else if !state.showBeforeAfterSplit, abs(g.translation.width) > abs(g.translation.height) * 1.1 {
                                    swipeOffset = dampedSwipeOffset(rawX: g.translation.width, canPrev: canPrev, canNext: canNext)
                                    swipeDirectionHint = g.translation.width < 0 ? (canNext ? 1 : 0) : (canPrev ? -1 : 0)
                                }
                            }
                            .onEnded { g in
                                if viewport.scale > 1.01 {
                                    dragStartOffset = nil
                                } else if !hasInteractiveOverlay && !state.showBeforeAfterSplit {
                                    if abs(g.translation.height) > abs(g.translation.width) * 1.1 &&
                                        (abs(g.translation.height) >= 48 || abs(g.predictedEndTranslation.height) >= 140) &&
                                        !state.presets.isEmpty && state.activePhoto != nil {
                                        cancelSwipe()
                                        state.navigatePreset(delta: g.translation.height < 0 ? 1 : -1)
                                    } else if abs(g.translation.width) >= 56 || abs(g.predictedEndTranslation.width) >= 150 {
                                        commitSwipe(delta: g.translation.width < 0 ? 1 : -1, canPrev: canPrev, canNext: canNext)
                                    } else {
                                        cancelSwipe()
                                    }
                                }
                            }
                    )
                    .onTapGesture(count: 1, coordinateSpace: .named("PhotoCanvasSpace")) { location in
                        handleLoupeClick(at: location, canvasSize: geo.size, fitSize: fitSize)
                    }
                } else if state.isLoadingPhoto {
                    VStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.regular)
                        Text("Decoding image...")
                            .font(.system(size: 12))
                            .foregroundColor(PCTheme.textSecondary)
                    }
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "photo")
                            .font(.system(size: 40, weight: .light))
                            .foregroundColor(PCTheme.textMuted)
                        Text("No photo selected")
                            .font(.system(size: 13))
                            .foregroundColor(PCTheme.textSecondary)
                        Button("Back to Grid") { state.mode = .catalog }
                            .buttonStyle(.borderedProminent)
                    }
                }

                // Screen-space Before / After split handle & labels (crisp 1:1 Retina at any zoom)
                if displayCG != nil && state.showBeforeAfterSplit && !displayStore.holdCompareOriginal && displayStore.originalImage != nil {
                    let scaledW = fitSize.width * viewport.scale
                    let scaledH = fitSize.height * viewport.scale
                    let imgLeft = (geo.size.width - scaledW) * 0.5 + effectiveOffset.width
                    let imgTop = (geo.size.height - scaledH) * 0.5 + effectiveOffset.height
                    let splitScreenX = imgLeft + scaledW * state.splitPosition
                    let lineTop = max(0, imgTop)
                    let lineBottom = min(geo.size.height, imgTop + scaledH)
                    let lineHeight = max(0, lineBottom - lineTop)
                    let lineMidY = lineTop + lineHeight * 0.5

                    ZStack {
                        Rectangle()
                            .fill(Color.white.opacity(0.9))
                            .frame(width: 1.5, height: lineHeight)
                        Circle()
                            .fill(PCTheme.panelBg.opacity(0.92))
                            .frame(width: 30, height: 30)
                            .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                            .overlay(
                                HStack(spacing: 2) {
                                    Image(systemName: "chevron.left")
                                    Image(systemName: "chevron.right")
                                }
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.white)
                            )
                    }
                    .position(x: splitScreenX, y: lineMidY)
                    .onHover { isHoveringSplitHandle = $0 }
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named("PhotoCanvasSpace"))
                            .onChanged { g in
                                isDraggingSplitHandle = true
                                let prev = state.splitPosition
                                var next = min(max((g.location.x - imgLeft) / max(1, scaledW), 0.02), 0.98)
                                if abs(next - 0.5) < 0.008 {
                                    next = 0.5
                                }
                                if (next == 0.5 && prev != 0.5) || ((prev - 0.5) * (next - 0.5) < 0) {
                                    PCHaptics.detent()
                                }
                                state.splitPosition = next
                            }
                            .onEnded { _ in
                                isDraggingSplitHandle = false
                            }
                    )

                    VStack {
                        HStack {
                            Text("BEFORE")
                                .font(.system(size: 10, weight: .bold))
                                .tracking(0.8)
                                .foregroundColor(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.65))
                                .clipShape(Capsule())
                            Spacer()
                            Text("AFTER")
                                .font(.system(size: 10, weight: .bold))
                                .tracking(0.8)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(PCTheme.accentWarm.opacity(0.9))
                                .foregroundColor(PCTheme.accentForeground)
                                .clipShape(Capsule())
                        }
                        .padding(.top, 14)
                        .padding(.horizontal, 14)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                }

                // Screen-space Clipping & ORIGINAL badges (never scaled/blurred by zoom)
                if displayCG != nil && state.showClippingOverlay && (displayStore.histogram.shadowClipPct > 0.2 || displayStore.histogram.highlightClipPct > 0.2) {
                    VStack {
                        HStack(spacing: 8) {
                            if displayStore.histogram.shadowClipPct > 0.2 {
                                Text(String(format: "Shadows %.1f%%", displayStore.histogram.shadowClipPct))
                                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 8).padding(.vertical, 3.5)
                                    .background(Color.blue.opacity(0.84))
                                    .clipShape(Capsule())
                            }
                            if displayStore.histogram.highlightClipPct > 0.2 {
                                Text(String(format: "Highlights %.1f%%", displayStore.histogram.highlightClipPct))
                                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 8).padding(.vertical, 3.5)
                                    .background(Color.red.opacity(0.84))
                                    .clipShape(Capsule())
                            }
                        }
                        .padding(.top, activeToolBanner != nil ? 48 : 14)
                        .onTapGesture {
                            state.showClippingOverlay = false
                        }
                        .help("Click to hide clipping indicator (J)")
                        Spacer()
                    }
                }

                if displayCG != nil && displayStore.holdCompareOriginal {
                    VStack {
                        Text("ORIGINAL")
                            .font(.system(size: 10, weight: .bold))
                            .tracking(1)
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.72))
                            .clipShape(Capsule())
                            .padding(.top, activeToolBanner != nil ? 48 : 14)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                }

                // Screen-space Portrait retouch suggestion callouts & clickable blemish rings (crisp 1:1 Retina at any zoom)
                if displayCG != nil && state.mode != .catalog && !state.showBeforeAfterSplit && !displayStore.holdCompareOriginal && !hasInteractiveOverlay {
                    PortraitAnnotationsOverlay(
                        canvasSize: geo.size,
                        fitSize: fitSize,
                        scale: viewport.scale,
                        offset: effectiveOffset
                    )
                    .frame(width: geo.size.width, height: geo.size.height)
                }

                // Native 1:1 Retina screen-space brush & picker overlay (reliable AppKit tracking + live strokes)
                if displayCG != nil && hasScreenSpaceBrushOrPicker {
                    CanvasBrushAndPickerOverlay(
                        canvasSize: geo.size,
                        fitSize: fitSize,
                        scale: viewport.scale,
                        offset: effectiveOffset
                    )
                    .frame(width: geo.size.width, height: geo.size.height)
                }

                // Transparent native AppKit multitouch monitor (pinch, smart-zoom, scroll pan, horizontal swipe)
                CanvasMultitouchBridge(
                    isEnabled: state.mode != .catalog && !state.isCompareMode,
                    hasImage: displayCG != nil,
                    isZoomed: viewport.scale > 1.01,
                    canSwipePhotos: !hasInteractiveOverlay && !state.photos.isEmpty,
                    canSwipePresets: !hasInteractiveOverlay && !state.presets.isEmpty && state.activePhoto != nil,
                    canNavigatePrev: canPrev,
                    canNavigateNext: canNext,
                    onZoomBy: { factor, anchor, fromPinch in
                        let prevScale = viewport.scale
                        viewport.setZoom(viewport.scale * factor, anchor: anchor, canvasSize: geo.size, fitSize: fitSize, fromPinch: fromPinch)
                        let nextScale = viewport.scale
                        if (prevScale > 1.02 && nextScale <= 1.02) || (prevScale < 0.98 && nextScale >= 0.98) {
                            PCHaptics.detent()
                        } else if (prevScale < 2.0 && nextScale >= 2.0) || (prevScale > 2.0 && nextScale <= 2.0) ||
                                  (prevScale < 4.0 && nextScale >= 4.0) || (prevScale > 4.0 && nextScale <= 4.0) {
                            PCHaptics.level()
                        } else if (prevScale > CanvasViewport.minScale + 0.01 && nextScale <= CanvasViewport.minScale + 0.001) ||
                                  (prevScale < CanvasViewport.maxScale - 0.05 && nextScale >= CanvasViewport.maxScale - 0.01) {
                            PCHaptics.boundaryBump()
                        }
                    },
                    onSmartZoom: { anchor in
                        handleLoupeClick(at: anchor, canvasSize: geo.size, fitSize: fitSize)
                    },
                    onPanBy: { dx, dy in
                        let prevOffset = viewport.offset
                        viewport.panBy(dx: dx, dy: dy, canvasSize: geo.size, fitSize: fitSize)
                        let moved = viewport.offset != prevOffset
                        if moved {
                            wasAtPanEdge = false
                        } else if abs(dx) + abs(dy) > 1.5 && !wasAtPanEdge {
                            wasAtPanEdge = true
                            PCHaptics.boundaryBump()
                        }
                    },
                    onSwipePreview: { rawX in
                        swipeOffset = dampedSwipeOffset(rawX: rawX, canPrev: canPrev, canNext: canNext)
                        swipeDirectionHint = rawX < -12 ? (canNext ? 1 : 0) : (rawX > 12 ? (canPrev ? -1 : 0) : 0)
                    },
                    onSwipeNavigate: { delta in
                        commitSwipe(delta: delta, canPrev: canPrev, canNext: canNext)
                    },
                    onVerticalSwipeNavigate: { delta in
                        state.navigatePreset(delta: delta)
                    },
                    onSwipeCancel: {
                        cancelSwipe()
                    },
                    onZoomModifierChange: { hint in
                        if zoomModifierHint != hint {
                            zoomModifierHint = hint
                        }
                    }
                )
                .frame(width: geo.size.width, height: geo.size.height)
                .allowsHitTesting(false)

                // Edge chevron feedback during horizontal photo swipe
                if viewport.scale <= 1.01 && abs(swipeOffset) > 16 && swipeDirectionHint != 0 {
                    let opacity = min(1.0, Double(abs(swipeOffset) - 14) / 42.0)
                    HStack {
                        if swipeDirectionHint < 0 && canPrev {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 34, height: 34)
                                .background(PCTheme.panelBg.opacity(0.84))
                                .clipShape(Circle())
                                .overlay(Circle().stroke(Color.white.opacity(0.22), lineWidth: 1))
                                .shadow(color: .black.opacity(0.5), radius: 8, y: 2)
                                .padding(.leading, 18)
                            Spacer()
                        } else if swipeDirectionHint > 0 && canNext {
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 34, height: 34)
                                .background(PCTheme.panelBg.opacity(0.84))
                                .clipShape(Circle())
                                .overlay(Circle().stroke(Color.white.opacity(0.22), lineWidth: 1))
                                .shadow(color: .black.opacity(0.5), radius: 8, y: 2)
                                .padding(.trailing, 18)
                        }
                    }
                    .opacity(opacity)
                    .allowsHitTesting(false)
                }

                // Centered transient triage stamp toast (Picked / Rejected / Rated)
                if let toast = state.triageToast {
                    let tint: Color = {
                        switch toast.colorName {
                        case "green": return PCTheme.pickGreen
                        case "red": return PCTheme.rejectRed
                        case "pink": return .pink
                        default: return PCTheme.accentWarm
                        }
                    }()
                    HStack(spacing: 8) {
                        Image(systemName: toast.icon)
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(tint)
                        Text(toast.text)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(.white)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(Color.black.opacity(0.76))
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(tint.opacity(0.45), lineWidth: 1))
                    .shadow(color: .black.opacity(0.55), radius: 14, y: 4)
                    .allowsHitTesting(false)
                    .transition(.scale(scale: 0.92).combined(with: .opacity))
                }

                // Compact bottom-center filter + triage HUDs for fast culling
                if displayCG != nil && viewport.scale <= 1.01 && !hasInteractiveOverlay, let photo = state.activePhoto {
                    VStack {
                        Spacer()
                        HStack(spacing: 8) {
                            if state.showFilmstrip {
                                FilmstripFilterHUD(selection: $state.filmstripFilter)
                            }
                            CanvasTriageHUD(
                                photo: photo,
                                index: activeIdx ?? 0,
                                total: navList.count,
                                autoAdvance: $state.autoAdvanceCulling,
                                onPick: { state.setFlag(photo.flag == 1 ? 0 : 1) },
                                onReject: { state.setFlag(photo.flag == -1 ? 0 : -1) },
                                onToggleFav: { state.toggleFavorite() },
                                onRate: { r in state.setRating(photo.rating == r ? 0 : r) },
                                onCompare: { state.toggleCompareMode() }
                            )
                        }
                        .padding(.bottom, 12)
                        .opacity(isHoveringCanvas ? 1.0 : 0.72)
                        .animation(.easeInOut(duration: 0.18), value: isHoveringCanvas)
                    }
                    .transition(.opacity)
                } else if displayCG == nil && state.showFilmstrip && state.filmstripFilter != .all {
                    VStack {
                        Spacer()
                        FilmstripFilterHUD(selection: $state.filmstripFilter)
                            .padding(.bottom, 12)
                    }
                    .transition(.opacity)
                }

                // Top-Center Interactive Tool Guidance Banner
                if let banner = activeToolBanner {
                    VStack {
                        HStack(spacing: 8) {
                            Image(systemName: banner.icon)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(PCTheme.accentWarm)
                            Text(banner.text)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(.white)
                            Button("Done", action: banner.onDone)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(PCTheme.accentForeground)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3)
                                .background(PCTheme.accentWarm)
                                .clipShape(Capsule())
                                .buttonStyle(.plain)
                                .pointingHand()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(PCTheme.panelBg.opacity(0.92))
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(PCTheme.accentWarm.opacity(0.35), lineWidth: 1))
                        .shadow(color: .black.opacity(0.5), radius: 8, y: 2)
                        .padding(.top, 14)
                        Spacer()
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                // Top-Right Face Zoom & Portrait Suggestions HUD Pill (shown whenever any face is detected)
                if state.mode != .catalog && !hasInteractiveOverlay && !state.showBeforeAfterSplit {
                    VStack {
                        HStack {
                            Spacer()
                            PortraitHUDTogglePill(
                                isZoomedOnFace: viewport.scale > 1.2 && activeFaceIndex > 0,
                                activeFaceIndex: max(0, activeFaceIndex - 1),
                                onZoomToFace: { zoomToNextFace(canvasSize: geo.size, fitSize: fitSize) }
                            )
                        }
                        .padding(.top, 12)
                        .padding(.trailing, 14)
                        Spacer()
                    }
                    .onChange(of: state.activePhotoID) { _, _ in activeFaceIndex = 0 }
                    .onChange(of: viewport.scale) { _, newScale in
                        if newScale <= 1.05 { activeFaceIndex = 0 }
                    }
                }

                // Floating Zoom HUD Pill (bottom-left)
                if displayCG != nil && (!viewport.isFit || viewport.showHUD) {
                    VStack {
                        Spacer()
                        HStack {
                            ZoomHUDView(
                                zoomScale: viewport.scale,
                                tileStore: state.zoomTiles,
                                faceCount: state.framedPortraitReport?.visibleFaces.count ?? 0,
                                onZoomToFace: (state.framedPortraitReport?.visibleFaces.isEmpty == false)
                                    ? { zoomToNextFace(canvasSize: geo.size, fitSize: fitSize) }
                                    : nil,
                                onZoomOut: {
                                    PCHaptics.level()
                                    viewport.setZoom(viewport.scale / 1.25, canvasSize: geo.size, fitSize: fitSize)
                                },
                                onZoomIn: {
                                    PCHaptics.level()
                                    viewport.setZoom(viewport.scale * 1.25, canvasSize: geo.size, fitSize: fitSize)
                                },
                                onFit: {
                                    PCHaptics.alignment()
                                    activeFaceIndex = 0
                                    viewport.resetZoom()
                                }
                            )
                            Spacer()
                        }
                        .padding(14)
                    }
                    .transition(.opacity)
                }

                // Interactive Navigator Mini-Map (bottom-right, visible when zoomed in)
                if let cg = displayCG, viewport.scale > 1.05 {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            NavigatorMiniMapView(
                                image: cg,
                                aspect: imgAspect,
                                canvasSize: geo.size,
                                fitSize: fitSize,
                                zoomScale: viewport.scale,
                                zoomOffset: viewport.offset,
                                onSetOffset: { newOffset in
                                    viewport.offset = viewport.clampPanOffset(
                                        newOffset, scale: viewport.scale, canvasSize: geo.size, fitSize: fitSize
                                    )
                                },
                                onHoverChange: { hovering in
                                    isHoveringMiniMap = hovering
                                },
                                onDragChange: { dragging in
                                    isDraggingMiniMap = dragging
                                }
                            )
                        }
                        .padding(14)
                    }
                    .transition(.opacity)
                }
            }
            .coordinateSpace(name: "PhotoCanvasSpace")
            .clipped()
            .onHover { hovering in
                withAnimation(.easeInOut(duration: 0.16)) {
                    isHoveringCanvas = hovering
                }
                syncCanvasCursor(hasImage: displayCG != nil)
            }
            .onChange(of: resolvedCanvasCursor(hasImage: displayCG != nil)) { _, _ in
                syncCanvasCursor(hasImage: displayCG != nil)
            }
            .onChange(of: dragStartOffset != nil) { _, _ in
                syncCanvasCursor(hasImage: displayCG != nil)
            }
            .onDisappear {
                CanvasCursorManager.clear()
            }
            .onChange(of: geo.size) { _, newSize in
                if viewport.scale > 1.001 {
                    viewport.offset = viewport.clampPanOffset(
                        viewport.offset, scale: viewport.scale, canvasSize: newSize, fitSize: fitSize
                    )
                }
            }
        }
    }

    private func dampedSwipeOffset(rawX: CGFloat, canPrev: Bool, canNext: Bool) -> CGFloat {
        if rawX > 0 {
            return canPrev ? min(120, rawX * 0.65) : min(26, rawX * 0.18)
        } else if rawX < 0 {
            return canNext ? max(-120, rawX * 0.65) : max(-26, rawX * 0.18)
        }
        return 0
    }

    private func commitSwipe(delta: Int, canPrev: Bool, canNext: Bool) {
        guard (delta > 0 && canNext) || (delta < 0 && canPrev) else {
            cancelSwipe()
            return
        }
        PCHaptics.alignment()
        state.navigatePhoto(delta: delta)
        swipeDirectionHint = 0
        swipeOffset = delta > 0 ? 36 : -36
        withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
            swipeOffset = 0
        }
    }

    private func cancelSwipe() {
        withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
            swipeOffset = 0
            swipeDirectionHint = 0
        }
    }

    private func computeFitSize(container: CGSize, aspect: CGFloat) -> CGSize {
        let pad: CGFloat = 28
        let cw = max(1, container.width - pad * 2)
        let ch = max(1, container.height - pad * 2)
        if cw / ch > aspect {
            return CGSize(width: ch * aspect, height: ch)
        } else {
            return CGSize(width: cw, height: cw / aspect)
        }
    }
}

private struct CropOverlayView: View {
    @EnvironmentObject var state: AppState
    let frameSize: CGSize
    var zoomScale: CGFloat = 1.0

    @State private var dragStartRect: CGRect?

    var body: some View {
        let inv = 1.0 / max(CanvasViewport.minScale, zoomScale)
        let cx = CGFloat(state.editParams.crop_x) * frameSize.width
        let cy = CGFloat(state.editParams.crop_y) * frameSize.height
        let cw = max(24, CGFloat(state.editParams.crop_w) * frameSize.width)
        let ch = max(24, CGFloat(state.editParams.crop_h) * frameSize.height)
        let cropRect = CGRect(x: cx, y: cy, width: cw, height: ch)

        ZStack(alignment: .topLeading) {
            // Dark outside mask
            Path { path in
                path.addRect(CGRect(origin: .zero, size: frameSize))
                path.addRect(cropRect)
            }
            .fill(Color.black.opacity(0.58), style: FillStyle(eoFill: true))

            // Crop frame + rule of thirds grid
            Rectangle()
                .stroke(Color.white, lineWidth: 1.5 * inv)
                .frame(width: cw, height: ch)
                .overlay(
                    ZStack {
                        HStack { Spacer(); Rectangle().fill(Color.white.opacity(0.35)).frame(width: max(0.5, 1.0 * inv)); Spacer(); Rectangle().fill(Color.white.opacity(0.35)).frame(width: max(0.5, 1.0 * inv)); Spacer() }
                        VStack { Spacer(); Rectangle().fill(Color.white.opacity(0.35)).frame(height: max(0.5, 1.0 * inv)); Spacer(); Rectangle().fill(Color.white.opacity(0.35)).frame(height: max(0.5, 1.0 * inv)); Spacer() }
                    }
                )
                .position(x: cropRect.midX, y: cropRect.midY)
                .onHover { hovering in
                    if hovering {
                        CanvasCursorManager.set(.openHand)
                    } else if dragStartRect == nil {
                        CanvasCursorManager.set(.crosshair)
                    }
                }
                .gesture(
                    DragGesture()
                        .onChanged { g in
                            CanvasCursorManager.set(.closedHand, forceDuringDrag: true)
                            let start = dragStartRect ?? CGRect(
                                x: CGFloat(state.editParams.crop_x),
                                y: CGFloat(state.editParams.crop_y),
                                width: CGFloat(state.editParams.crop_w),
                                height: CGFloat(state.editParams.crop_h)
                            )
                            dragStartRect = start
                            let dx = g.translation.width / max(1, frameSize.width)
                            let dy = g.translation.height / max(1, frameSize.height)
                            let nx = min(max(start.origin.x + dx, 0), 1 - start.width)
                            let ny = min(max(start.origin.y + dy, 0), 1 - start.height)
                            state.dragCrop(to: CGRect(x: nx, y: ny, width: start.width, height: start.height))
                        }
                        .onEnded { _ in
                            dragStartRect = nil
                            CanvasCursorManager.set(.openHand)
                            state.commitUndoSnapshot()
                        }
                )

            // 4 corner handles
            cornerHandle(x: cropRect.minX, y: cropRect.minY, left: true, top: true, inv: inv)
            cornerHandle(x: cropRect.maxX, y: cropRect.minY, left: false, top: true, inv: inv)
            cornerHandle(x: cropRect.minX, y: cropRect.maxY, left: true, top: false, inv: inv)
            cornerHandle(x: cropRect.maxX, y: cropRect.maxY, left: false, top: false, inv: inv)
        }
        .frame(width: frameSize.width, height: frameSize.height)
    }

    private func cornerHandle(x: CGFloat, y: CGFloat, left: Bool, top: Bool, inv: CGFloat) -> some View {
        Circle()
            .fill(PCTheme.accentWarm)
            .frame(width: 14, height: 14)
            .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
            .scaleEffect(inv)
            .position(x: x, y: y)
            .gesture(
                DragGesture()
                    .onChanged { g in
                        let start = dragStartRect ?? CGRect(
                            x: CGFloat(state.editParams.crop_x),
                            y: CGFloat(state.editParams.crop_y),
                            width: CGFloat(state.editParams.crop_w),
                            height: CGFloat(state.editParams.crop_h)
                        )
                        dragStartRect = start
                        let dx = g.translation.width / max(1, frameSize.width)
                        let dy = g.translation.height / max(1, frameSize.height)
                        var minX = start.minX, maxX = start.maxX
                        var minY = start.minY, maxY = start.maxY
                        if left { minX = min(max(0, start.minX + dx), maxX - 0.1) }
                        else { maxX = max(min(1, start.maxX + dx), minX + 0.1) }
                        if top { minY = min(max(0, start.minY + dy), maxY - 0.1) }
                        else { maxY = max(min(1, start.maxY + dy), minY + 0.1) }
                        state.dragCrop(to: CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY))
                    }
                    .onEnded { _ in
                        dragStartRect = nil
                        state.commitUndoSnapshot()
                    }
            )
    }
}

private struct CenterCrosshairOverlay: View {
    let frameSize: CGSize
    var zoomScale: CGFloat = 1.0
    @Binding var nx: Double
    @Binding var ny: Double
    let color: Color
    let icon: String
    let onCommit: () -> Void

    var body: some View {
        let inv = 1.0 / max(CanvasViewport.minScale, zoomScale)
        let px = CGFloat(nx) * frameSize.width
        let py = CGFloat(ny) * frameSize.height

        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { g in
                            nx = min(max(Double(g.location.x / max(1, frameSize.width)), 0.0), 1.0)
                            ny = min(max(Double(g.location.y / max(1, frameSize.height)), 0.0), 1.0)
                        }
                        .onEnded { _ in
                            onCommit()
                        }
                )

            ZStack {
                Circle()
                    .stroke(color, lineWidth: 1.5)
                    .frame(width: 34, height: 34)
                    .shadow(color: .black.opacity(0.7), radius: 3)
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(color)
                    .shadow(color: .black.opacity(0.8), radius: 2)
            }
            .scaleEffect(inv)
            .position(x: px, y: py)
            .allowsHitTesting(false)
        }
        .frame(width: frameSize.width, height: frameSize.height)
    }
}

// MARK: - Native AppKit Multitouch Monitor (Incremental Pinch, Smart-Zoom, Scroll Pan, Photo Swipes)

struct CanvasMultitouchPayload: Sendable {
    var type: NSEvent.EventType
    var windowID: ObjectIdentifier?
    var locationInWindow: CGPoint
    var magnification: CGFloat = 0
    var scrollDX: CGFloat = 0
    var scrollDY: CGFloat = 0
    var swipeDeltaX: CGFloat = 0
    var swipeDeltaY: CGFloat = 0
    var hasPreciseScrollingDeltas: Bool = false
    var phaseRaw: UInt = 0
    var momentumRaw: UInt = 0
    var timestamp: TimeInterval = 0
    var zoomMod: Bool = false
}

final class PassiveBridgeView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct CanvasMultitouchBridge: NSViewRepresentable {
    var isEnabled: Bool
    var hasImage: Bool
    var isZoomed: Bool
    var canSwipePhotos: Bool
    var canSwipePresets: Bool = false
    var canNavigatePrev: Bool
    var canNavigateNext: Bool
    var onZoomBy: (CGFloat, CGPoint, Bool) -> Void
    var onSmartZoom: (CGPoint) -> Void
    var onPanBy: (CGFloat, CGFloat) -> Void
    var onSwipePreview: (CGFloat) -> Void
    var onSwipeNavigate: (Int) -> Void
    var onVerticalSwipeNavigate: ((Int) -> Void)? = nil
    var onSwipeCancel: () -> Void
    var onZoomModifierChange: ((Int) -> Void)? = nil

    /// Extracts ONLY the NSEvent properties valid for `event.type` so AppKit never throws
    /// NSInternalInconsistencyException ("Invalid message sent to event").
    static func extractPayload(from event: NSEvent) -> CanvasMultitouchPayload {
        var payload = CanvasMultitouchPayload(
            type: event.type,
            windowID: event.window.map(ObjectIdentifier.init),
            locationInWindow: event.locationInWindow,
            timestamp: event.timestamp,
            zoomMod: event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option)
        )
        switch event.type {
        case .magnify:
            payload.magnification = event.magnification
        case .smartMagnify:
            break
        case .swipe:
            payload.swipeDeltaX = event.deltaX
            payload.swipeDeltaY = event.deltaY
        case .scrollWheel:
            payload.scrollDX = event.scrollingDeltaX
            payload.scrollDY = event.scrollingDeltaY
            payload.hasPreciseScrollingDeltas = event.hasPreciseScrollingDeltas
            payload.phaseRaw = event.phase.rawValue
            payload.momentumRaw = event.momentumPhase.rawValue
        default:
            break
        }
        return payload
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> PassiveBridgeView {
        let view = PassiveBridgeView()
        context.coordinator.view = view
        context.coordinator.update(from: self)
        context.coordinator.installMonitor()
        return view
    }

    func updateNSView(_ nsView: PassiveBridgeView, context: Context) {
        context.coordinator.view = nsView
        context.coordinator.update(from: self)
    }

    static func dismantleNSView(_ nsView: PassiveBridgeView, coordinator: Coordinator) {
        coordinator.removeMonitor()
    }

    final class Coordinator {
        weak var view: PassiveBridgeView?
        var isEnabled = true
        var hasImage = false
        var isZoomed = false
        var canSwipePhotos = false
        var canSwipePresets = false
        var canNavigatePrev = false
        var canNavigateNext = false
        var onZoomBy: ((CGFloat, CGPoint, Bool) -> Void)?
        var onSmartZoom: ((CGPoint) -> Void)?
        var onPanBy: ((CGFloat, CGFloat) -> Void)?
        var onSwipePreview: ((CGFloat) -> Void)?
        var onSwipeNavigate: ((Int) -> Void)?
        var onVerticalSwipeNavigate: ((Int) -> Void)?
        var onSwipeCancel: (() -> Void)?
        var onZoomModifierChange: ((Int) -> Void)?

        private var monitor: Any?

        func update(from bridge: CanvasMultitouchBridge) {
            isEnabled = bridge.isEnabled
            hasImage = bridge.hasImage
            isZoomed = bridge.isZoomed
            canSwipePhotos = bridge.canSwipePhotos
            canSwipePresets = bridge.canSwipePresets
            canNavigatePrev = bridge.canNavigatePrev
            canNavigateNext = bridge.canNavigateNext
            onZoomBy = bridge.onZoomBy
            onSmartZoom = bridge.onSmartZoom
            onPanBy = bridge.onPanBy
            onSwipePreview = bridge.onSwipePreview
            onSwipeNavigate = bridge.onSwipeNavigate
            onVerticalSwipeNavigate = bridge.onVerticalSwipeNavigate
            onSwipeCancel = bridge.onSwipeCancel
            onZoomModifierChange = bridge.onZoomModifierChange
        }

        private func resetSwipeIfNeeded() {
            onSwipeCancel?()
        }

        @MainActor
        func handlePayload(_ payload: CanvasMultitouchPayload, localPoint: CGPoint, boundsHeight: CGFloat) -> Bool {
            guard isEnabled else { return false }
            let swiftPt = CGPoint(x: localPoint.x, y: boundsHeight - localPoint.y)
            let scrollDX = payload.scrollDX
            let scrollDY = payload.scrollDY
            let precise = payload.hasPreciseScrollingDeltas

            switch payload.type {
            case .magnify:
                guard hasImage else { return false }
                resetSwipeIfNeeded()
                let mag = min(max(payload.magnification, -0.5), 0.5)
                let factor = exp(mag * 1.25)
                onZoomBy?(factor, swiftPt, true)
                return true

            case .smartMagnify:
                guard hasImage else { return false }
                resetSwipeIfNeeded()
                onSmartZoom?(swiftPt)
                return true

            case .swipe:
                guard !isZoomed else { return false }
                if abs(payload.swipeDeltaX) >= abs(payload.swipeDeltaY) {
                    guard canSwipePhotos && abs(payload.swipeDeltaX) > 0.1 else { return false }
                    // Per NSEvent.h: deltaX == 1 is swipe left (next), -1 is swipe right (prev).
                    onSwipeNavigate?(payload.swipeDeltaX > 0 ? 1 : -1)
                    return true
                } else {
                    guard canSwipePresets && abs(payload.swipeDeltaY) > 0.1 else { return false }
                    // Per NSEvent.h: deltaY == 1 is swipe up (next), -1 is swipe down (prev).
                    onVerticalSwipeNavigate?(payload.swipeDeltaY > 0 ? 1 : -1)
                    return true
                }

            case .scrollWheel:
                if payload.zoomMod {
                    guard hasImage else { return false }
                    resetSwipeIfNeeded()
                    let sens: CGFloat = precise ? 0.008 : 0.06
                    let factor = exp(scrollDY * sens)
                    if abs(factor - 1.0) > 0.0005 {
                        onZoomBy?(max(0.5, min(2.0, factor)), swiftPt, false)
                    }
                    return true
                }
                if isZoomed {
                    guard hasImage else { return false }
                    resetSwipeIfNeeded()
                    let scale: CGFloat = precise ? 1.0 : 14.0
                    onPanBy?(scrollDX * scale, scrollDY * scale)
                    return true
                }

                // Never switch photos or filters from macOS touch-scroll / wheel events over the image.
                resetSwipeIfNeeded()
                return false

            default:
                return false
            }
        }

        func installMonitor() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.magnify, .scrollWheel, .smartMagnify, .swipe, .flagsChanged]) { [weak self] event in
                if event.type == .flagsChanged {
                    let flags = event.modifierFlags
                    let hint: Int
                    if flags.contains(.option) && !flags.contains(.command) {
                        hint = -1
                    } else if flags.contains(.command) {
                        hint = 1
                    } else {
                        hint = 0
                    }
                    let eventWin = event.window.map(ObjectIdentifier.init)
                    MainActor.assumeIsolated {
                        guard let self, self.isEnabled, let view = self.view,
                              !view.isHiddenOrHasHiddenAncestor,
                              let win = view.window,
                              eventWin == ObjectIdentifier(win) else {
                            return
                        }
                        self.onZoomModifierChange?(hint)
                    }
                    return event
                }

                let payload = CanvasMultitouchBridge.extractPayload(from: event)

                let consumed: Bool = MainActor.assumeIsolated {
                    guard let self, self.isEnabled, let eventWin = payload.windowID, let view = self.view,
                          !view.isHiddenOrHasHiddenAncestor,
                          let win = view.window, ObjectIdentifier(win) == eventWin,
                          win.attachedSheet == nil, win.isKeyWindow else {
                        return false
                    }
                    let pt = view.convert(payload.locationInWindow, from: nil)
                    guard view.bounds.contains(pt) else { return false }
                    return self.handlePayload(payload, localPoint: pt, boundsHeight: view.bounds.height)
                }
                return consumed ? nil : event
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

// MARK: - Bottom-Center Canvas Triage HUD

private struct CanvasTriageHUD: View {
    let photo: PhotoItem
    let index: Int
    let total: Int
    @Binding var autoAdvance: Bool
    let onPick: () -> Void
    let onReject: () -> Void
    let onToggleFav: () -> Void
    let onRate: (Int) -> Void
    let onCompare: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text("\(index + 1) / \(max(1, total))")
                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                .foregroundColor(PCTheme.textMuted)
                .padding(.trailing, 2)

            PCHairline(vertical: true).frame(height: 14)

            Button(action: onPick) {
                Image(systemName: photo.flag == 1 ? "flag.fill" : "flag")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(photo.flag == 1 ? PCTheme.pickGreen : PCTheme.textSecondary)
                    .frame(width: 24, height: 24)
                    .background(RoundedRectangle(cornerRadius: 5).fill(photo.flag == 1 ? PCTheme.pickGreen.opacity(0.18) : Color.clear))
            }
            .buttonStyle(.plain)
            .pointingHand()
            .help("Pick (P)")
            .shortcutHint("P", alignment: .top, x: 0, y: -9)

            Button(action: onReject) {
                Image(systemName: photo.flag == -1 ? "xmark.circle.fill" : "xmark.circle")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(photo.flag == -1 ? PCTheme.rejectRed : PCTheme.textSecondary)
                    .frame(width: 24, height: 24)
                    .background(RoundedRectangle(cornerRadius: 5).fill(photo.flag == -1 ? PCTheme.rejectRed.opacity(0.18) : Color.clear))
            }
            .buttonStyle(.plain)
            .pointingHand()
            .help("Reject (X)")
            .shortcutHint("X", alignment: .top, x: 0, y: -9)

            Button(action: onToggleFav) {
                Image(systemName: photo.isFavorite ? "heart.fill" : "heart")
                    .font(.system(size: 11))
                    .foregroundColor(photo.isFavorite ? .pink : PCTheme.textSecondary)
                    .frame(width: 24, height: 24)
                    .background(RoundedRectangle(cornerRadius: 5).fill(photo.isFavorite ? Color.pink.opacity(0.18) : Color.clear))
            }
            .buttonStyle(.plain)
            .pointingHand()
            .help("Favorite (F)")
            .shortcutHint("F", alignment: .top, x: 0, y: -9)

            HStack(spacing: 2) {
                ForEach(1...5, id: \.self) { star in
                    Button {
                        onRate(star)
                    } label: {
                        Image(systemName: photo.rating >= star ? "star.fill" : "star")
                            .font(.system(size: 10))
                            .foregroundColor(photo.rating >= star ? PCTheme.accentWarm : PCTheme.textMuted.opacity(0.65))
                    }
                    .accessibilityLabel("\(star) star\(star == 1 ? "" : "s")")
                    .buttonStyle(.plain)
                    .pointingHand()
                }
            }
            .padding(.horizontal, 2)

            PCHairline(vertical: true).frame(height: 14)

            Button {
                autoAdvance.toggle()
            } label: {
                HStack(spacing: 3) {
                    Text("Auto")
                    Image(systemName: "arrow.right")
                        .font(.system(size: 10, weight: .bold))
                }
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(autoAdvance ? PCTheme.accentForeground : PCTheme.textSecondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3.5)
                .background(RoundedRectangle(cornerRadius: 5).fill(autoAdvance ? PCTheme.accentWarm : Color.white.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .pointingHand()
            .help("Auto-Advance after Pick/Reject/Rate (⇧A)")
            .shortcutHint("⇧A", alignment: .top, x: 0, y: -9)

            Button(action: onCompare) {
                Image(systemName: "rectangle.split.2x1")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(PCTheme.textSecondary)
                    .frame(width: 24, height: 24)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .pointingHand()
            .help("Compare Side-by-Side (C)")
            .shortcutHint("C", alignment: .top, x: 0, y: -9)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(Capsule().fill(.ultraThinMaterial))
        .background(Capsule().fill(PCTheme.glassTint))
        .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 10, y: 3)
    }
}

// MARK: - Floating Zoom HUD Pill

private struct ZoomTileCanvasBridge: View {
    @ObservedObject var tileStore: ZoomTileStore
    @ObservedObject var viewport: CanvasViewport
    let canvasSize: CGSize
    let fitSize: CGSize
    let proxyRendered: ManagedImage?
    let params: pc_edit_params_t
    let applyCrop: Bool
    let showClipping: Bool
    let showFocusMask: Bool
    let hasImage: Bool

    private func trigger() {
        guard hasImage else { return }
        tileStore.updateViewport(
            scale: viewport.scale,
            offset: viewport.offset,
            canvasSize: canvasSize,
            fitSize: fitSize,
            proxyRendered: proxyRendered,
            params: params,
            applyCrop: applyCrop,
            showClipping: showClipping,
            showFocusMask: showFocusMask
        )
    }

    var body: some View {
        ZoomTileLayerView(
            activeROI: tileStore.isSuppressed ? nil : tileStore.activeROI,
            fitSize: fitSize,
            canvasSize: canvasSize,
            scale: viewport.scale,
            offset: viewport.offset
        )
        .onAppear { trigger() }
        .onChange(of: viewport.transform) { _, _ in trigger() }
        .onChange(of: hasImage) { _, _ in trigger() }
        .onChange(of: canvasSize) { _, _ in trigger() }
        .onChange(of: fitSize) { _, _ in trigger() }
        .onChange(of: showClipping) { _, _ in trigger() }
        .onChange(of: showFocusMask) { _, _ in trigger() }
    }
}

private struct ZoomHUDView: View {
    let zoomScale: CGFloat
    @ObservedObject var tileStore: ZoomTileStore
    var faceCount: Int = 0
    var onZoomToFace: (() -> Void)? = nil
    let onZoomOut: () -> Void
    let onZoomIn: () -> Void
    let onFit: () -> Void

    private var isFit: Bool { abs(zoomScale - 1.0) <= 0.01 }
    private var canZoomOut: Bool { zoomScale > CanvasViewport.minScale + 0.01 }

    var body: some View {
        HStack(spacing: 6) {
            Button(action: onZoomOut) {
                Image(systemName: "minus")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundColor(!canZoomOut ? PCTheme.textMuted : PCTheme.textPrimary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHand(canZoomOut)
            .disabled(!canZoomOut)

            Text(isFit ? "Fit" : "\(Int((zoomScale * 100).rounded()))%")
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundColor(.white)
                .frame(minWidth: 40)

            if zoomScale > 1.25 && (tileStore.isLoading || tileStore.isFullDetailReady) {
                HStack(spacing: 3) {
                    if tileStore.isLoading {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.65)
                            .frame(width: 10, height: 10)
                    }
                    Text("HD")
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .foregroundColor(tileStore.isFullDetailReady ? PCTheme.accentWarm : PCTheme.textMuted)
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 1.5)
                .background(
                    Capsule()
                        .fill(tileStore.isFullDetailReady ? PCTheme.accentWarmSoft : Color.white.opacity(0.08))
                )
            }

            Button(action: onZoomIn) {
                Image(systemName: "plus")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundColor(zoomScale >= CanvasViewport.maxScale - 0.01 ? PCTheme.textMuted : PCTheme.textPrimary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHand(zoomScale < CanvasViewport.maxScale - 0.01)
            .disabled(zoomScale >= CanvasViewport.maxScale - 0.01)

            if faceCount > 0, let onZoomToFace {
                Divider().frame(height: 14).background(Color.white.opacity(0.2))
                Button(action: onZoomToFace) {
                    Image(systemName: "viewfinder")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(PCTheme.accentWarm)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHand()
                .help(faceCount > 1 ? "Zoom to Face (\(faceCount))" : "Zoom to Face")
            }

            if !isFit {
                Divider().frame(height: 14).background(Color.white.opacity(0.2))
                Button(action: onFit) {
                    Text("Fit")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(PCTheme.accentWarm)
                        .padding(.horizontal, 5)
                        .frame(height: 22)
                }
                .buttonStyle(.plain)
                .pointingHand()
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(.ultraThinMaterial))
        .background(Capsule().fill(PCTheme.glassTint))
        .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 8, y: 2)
    }
}

// MARK: - Interactive Navigator Mini-Map

private struct NavigatorMiniMapView: View {
    let image: CGImage
    let aspect: CGFloat
    let canvasSize: CGSize
    let fitSize: CGSize
    let zoomScale: CGFloat
    let zoomOffset: CGSize
    let onSetOffset: (CGSize) -> Void
    var onHoverChange: ((Bool) -> Void)? = nil
    var onDragChange: ((Bool) -> Void)? = nil

    var body: some View {
        let maxW: CGFloat = 124
        let maxH: CGFloat = 84
        let mapSize: CGSize = (maxW / maxH > aspect)
            ? CGSize(width: maxH * aspect, height: maxH)
            : CGSize(width: maxW, height: maxW / aspect)

        let scaledW = max(1, fitSize.width * zoomScale)
        let scaledH = max(1, fitSize.height * zoomScale)
        let fracW = min(1, canvasSize.width / scaledW)
        let fracH = min(1, canvasSize.height / scaledH)
        let normCenterX = min(max(0.5 - zoomOffset.width / scaledW, fracW / 2), 1 - fracW / 2)
        let normCenterY = min(max(0.5 - zoomOffset.height / scaledH, fracH / 2), 1 - fracH / 2)

        ZStack {
            CALayerImageView(image: image)
                .frame(width: mapSize.width, height: mapSize.height)

            Rectangle()
                .fill(Color.black.opacity(0.28))
                .frame(width: mapSize.width, height: mapSize.height)
                .mask(
                    Path { p in
                        p.addRect(CGRect(origin: .zero, size: mapSize))
                        p.addRect(CGRect(
                            x: (normCenterX - fracW / 2) * mapSize.width,
                            y: (normCenterY - fracH / 2) * mapSize.height,
                            width: fracW * mapSize.width,
                            height: fracH * mapSize.height
                        ))
                    }
                    .fill(style: FillStyle(eoFill: true))
                )

            Rectangle()
                .stroke(PCTheme.accentWarm, lineWidth: 1.5)
                .frame(width: max(8, fracW * mapSize.width), height: max(8, fracH * mapSize.height))
                .position(x: normCenterX * mapSize.width, y: normCenterY * mapSize.height)
        }
        .frame(width: mapSize.width, height: mapSize.height)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.22), lineWidth: 1))
        .shadow(color: .black.opacity(0.55), radius: 10, y: 3)
        .contentShape(Rectangle())
        .onHover { hovering in
            onHoverChange?(hovering)
        }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { g in
                    onDragChange?(true)
                    let nx = min(max(g.location.x / max(1, mapSize.width), 0), 1)
                    let ny = min(max(g.location.y / max(1, mapSize.height), 0), 1)
                    onSetOffset(CGSize(
                        width: (0.5 - nx) * scaledW,
                        height: (0.5 - ny) * scaledH
                    ))
                }
                .onEnded { _ in
                    onDragChange?(false)
                }
        )
    }
}

// MARK: - Pro Tools Interactive Canvas Overlays

private struct SpeedEditDragOverlay: View {
    let onDelta: (CGFloat) -> Void
    @State private var lastX: CGFloat?

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        let prev = lastX ?? g.startLocation.x
                        let dx = g.location.x - prev
                        lastX = g.location.x
                        if abs(dx) > 0.01 {
                            onDelta(dx)
                        }
                    }
                    .onEnded { _ in
                        lastX = nil
                    }
            )
    }
}

// MARK: - Screen-Space Brush & Picker Overlay (1:1 Retina, Live Strokes, AppKit Tracking)

private struct CanvasCursorTracker: NSViewRepresentable {
    var onCursorChange: (CGPoint?) -> Void

    final class PassiveTrackerView: NSView {
        var onWindowAttach: (() -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindowAttach?()
        }
    }

    final class Coordinator {
        weak var view: PassiveTrackerView?
        var onCursorChange: ((CGPoint?) -> Void)?
        private var monitor: Any?

        func installMonitor() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseDown, .leftMouseUp]) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, let view = self.view,
                          !view.isHiddenOrHasHiddenAncestor,
                          let win = view.window,
                          win.isKeyWindow,
                          win.attachedSheet == nil,
                          event.window === win else {
                        return
                    }
                    self.reportLocation(event.locationInWindow, in: view)
                }
                return event
            }
        }

        @MainActor
        func syncInitialCursor() {
            guard let view, !view.isHiddenOrHasHiddenAncestor, let win = view.window else { return }
            reportLocation(win.mouseLocationOutsideOfEventStream, in: view)
        }

        @MainActor
        private func reportLocation(_ locationInWindow: NSPoint, in view: NSView) {
            let local = view.convert(locationInWindow, from: nil)
            if view.bounds.contains(local) {
                onCursorChange?(CGPoint(x: local.x, y: view.bounds.height - local.y))
            } else {
                onCursorChange?(nil)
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

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> PassiveTrackerView {
        let view = PassiveTrackerView()
        context.coordinator.view = view
        context.coordinator.onCursorChange = onCursorChange
        view.onWindowAttach = { [weak coordinator = context.coordinator] in
            MainActor.assumeIsolated {
                coordinator?.syncInitialCursor()
            }
        }
        context.coordinator.installMonitor()
        return view
    }

    func updateNSView(_ nsView: PassiveTrackerView, context: Context) {
        context.coordinator.view = nsView
        context.coordinator.onCursorChange = onCursorChange
        context.coordinator.syncInitialCursor()
    }

    static func dismantleNSView(_ nsView: PassiveTrackerView, coordinator: Coordinator) {
        coordinator.removeMonitor()
    }
}

private struct CanvasBrushAndPickerOverlay: View {
    @EnvironmentObject var state: AppState
    let canvasSize: CGSize
    let fitSize: CGSize
    let scale: CGFloat
    let offset: CGSize

    @State private var cursorPos: CGPoint?
    @State private var activeEraseStroke: [(nx: Float, ny: Float, r: Float)] = []
    @State private var activeMaskStroke: [(nx: Float, ny: Float, r: Float, erase: Bool)] = []

    private var scaledW: CGFloat { fitSize.width * scale }
    private var scaledH: CGFloat { fitSize.height * scale }
    private var imgLeft: CGFloat { (canvasSize.width - scaledW) * 0.5 + offset.width }
    private var imgTop: CGFloat { (canvasSize.height - scaledH) * 0.5 + offset.height }
    private var imageRect: CGRect { CGRect(x: imgLeft, y: imgTop, width: scaledW, height: scaledH) }
    private var minScaledDim: CGFloat { max(1, min(scaledW, scaledH)) }
    private var fitMinDim: CGFloat { max(1, min(fitSize.width, fitSize.height)) }

    private var eraseRadiusNorm: Float {
        Float(max(0.01, min(0.25, state.eraseBrushSize / Double(fitMinDim) * 1.4)))
    }

    private var maskRadiusNorm: Float {
        Float(max(0.01, min(0.35, state.maskBrushSize / Double(fitMinDim) * 1.4)))
    }

    private var dodgeBurnRadiusNorm: Float {
        Float(max(0.02, min(0.32, state.dodgeBurnBrushSize / 260.0)))
    }

    private func screenDiameter(for normRadius: Float) -> CGFloat {
        max(14, CGFloat(normRadius) * minScaledDim * 2.0)
    }

    private func toNorm(_ pt: CGPoint) -> (Float, Float) {
        let nx = Float(max(0, min(1, (pt.x - imgLeft) / max(1, scaledW))))
        let ny = Float(max(0, min(1, (pt.y - imgTop) / max(1, scaledH))))
        return (nx, ny)
    }

    private func fromNorm(_ nx: Float, _ ny: Float) -> CGPoint {
        CGPoint(
            x: imgLeft + CGFloat(nx) * scaledW,
            y: imgTop + CGFloat(ny) * scaledH
        )
    }

    private func subsample<T>(_ items: [T], maxCount: Int) -> [T] {
        guard maxCount > 0, !items.isEmpty else { return [] }
        if items.count <= maxCount { return items }
        if maxCount == 1 { return [items[0]] }
        return (0..<maxCount).map { i in
            let idx = Int((Double(i) / Double(maxCount - 1) * Double(items.count - 1)).rounded())
            return items[min(items.count - 1, max(0, idx))]
        }
    }

    var body: some View {
        ZStack {
            // 1. Live stroke previews & existing tool markers (clipped to image bounds)
            Canvas { context, _ in
                context.clip(to: Path(imageRect))

                if state.isErasingObjects {
                    let count = Int(state.editParams.erase_stroke_count)
                    for i in 0..<count {
                        let s = state.editParams.eraseStroke(at: i)
                        let c = fromNorm(s.x, s.y)
                        let d = screenDiameter(for: s.radius)
                        let rect = CGRect(x: c.x - d * 0.5, y: c.y - d * 0.5, width: d, height: d)
                        context.stroke(
                            Path(ellipseIn: rect),
                            with: .color(Color.red.opacity(0.45)),
                            style: StrokeStyle(lineWidth: 1.5, dash: [4, 4])
                        )
                    }

                    for pt in activeEraseStroke {
                        let c = fromNorm(pt.nx, pt.ny)
                        let d = screenDiameter(for: pt.r)
                        let rect = CGRect(x: c.x - d * 0.5, y: c.y - d * 0.5, width: d, height: d)
                        context.fill(Path(ellipseIn: rect), with: .color(Color.red.opacity(0.42)))
                        context.stroke(Path(ellipseIn: rect), with: .color(Color.red.opacity(0.85)), lineWidth: 1.25)
                    }
                } else if state.isPaintingMask,
                          let midx = state.activeMaskIndex,
                          midx >= 0,
                          midx < Int(state.editParams.mask_count) {
                    let layer = state.editParams.maskLayer(at: midx)
                    let savedCount = Int(layer.stroke_count)
                    if savedCount > 0 || !activeMaskStroke.isEmpty {
                        context.drawLayer { layerCtx in
                            for i in 0..<savedCount {
                                let s = layer.maskStroke(at: i)
                                let c = fromNorm(s.x, s.y)
                                let d = screenDiameter(for: s.radius)
                                let rect = CGRect(x: c.x - d * 0.5, y: c.y - d * 0.5, width: d, height: d)
                                if s.erase != 0 {
                                    layerCtx.blendMode = .destinationOut
                                    layerCtx.fill(Path(ellipseIn: rect), with: .color(.white))
                                    layerCtx.blendMode = .normal
                                } else {
                                    layerCtx.fill(Path(ellipseIn: rect), with: .color(Color.red.opacity(0.34)))
                                }
                            }
                            for pt in activeMaskStroke {
                                let c = fromNorm(pt.nx, pt.ny)
                                let d = screenDiameter(for: pt.r)
                                let rect = CGRect(x: c.x - d * 0.5, y: c.y - d * 0.5, width: d, height: d)
                                if pt.erase {
                                    layerCtx.blendMode = .destinationOut
                                    layerCtx.fill(Path(ellipseIn: rect), with: .color(.white))
                                    layerCtx.blendMode = .normal
                                } else {
                                    layerCtx.fill(Path(ellipseIn: rect), with: .color(Color.red.opacity(0.34)))
                                }
                            }
                        }
                    }
                } else if state.isPickingLensFocus {
                    let fx = state.editParams.lens_blur_focus_x
                    let fy = state.editParams.lens_blur_focus_y
                    if fx > 0 || fy > 0 {
                        let c = fromNorm(fx, fy)
                        let rect = CGRect(x: c.x - 13, y: c.y - 13, width: 26, height: 26)
                        context.stroke(Path(ellipseIn: rect), with: .color(Color.black.opacity(0.65)), lineWidth: 3)
                        context.stroke(Path(ellipseIn: rect), with: .color(PCTheme.accentWarm), lineWidth: 1.5)
                        let dot = CGRect(x: c.x - 2.5, y: c.y - 2.5, width: 5, height: 5)
                        context.fill(Path(ellipseIn: dot), with: .color(PCTheme.accentWarm))
                    }
                }
            }
            .frame(width: canvasSize.width, height: canvasSize.height)
            .allowsHitTesting(false)

            // 2. Interactive gesture surface
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { g in
                            let loc = g.location
                            cursorPos = loc
                            let (nx, ny) = toNorm(loc)

                            if state.isErasingObjects {
                                let r = eraseRadiusNorm
                                let minStep = max(4, screenDiameter(for: r) * 0.16)
                                if let last = activeEraseStroke.last {
                                    let lastPt = fromNorm(last.nx, last.ny)
                                    if hypot(loc.x - lastPt.x, loc.y - lastPt.y) < minStep { return }
                                }
                                activeEraseStroke.append((nx: nx, ny: ny, r: r))
                            } else if state.isPaintingMask, state.activeMaskIndex != nil {
                                let r = maskRadiusNorm
                                let minStep = max(4, screenDiameter(for: r) * 0.18)
                                if let last = activeMaskStroke.last {
                                    let lastPt = fromNorm(last.nx, last.ny)
                                    if hypot(loc.x - lastPt.x, loc.y - lastPt.y) < minStep { return }
                                }
                                activeMaskStroke.append((nx: nx, ny: ny, r: r, erase: state.maskBrushErase))
                            } else if state.isDodgeBurnActive {
                                state.applyDodgeBurnAt(nx: nx, ny: ny, commit: false)
                            }
                        }
                        .onEnded { g in
                            let (nx, ny) = toNorm(g.location)
                            if state.isErasingObjects {
                                let pending = activeEraseStroke
                                activeEraseStroke = []
                                let remaining = max(0, Int(PC_MAX_ERASE_STROKES) - Int(state.editParams.erase_stroke_count))
                                let toCommit = subsample(pending, maxCount: remaining)
                                if !toCommit.isEmpty {
                                    state.updateParams({ p in
                                        for pt in toCommit {
                                            p.addEraseStroke(x: pt.nx, y: pt.ny, radius: pt.r)
                                        }
                                    }, commit: true)
                                    state.scheduleRender(interactive: false)
                                }
                            } else if state.isPaintingMask, let midx = state.activeMaskIndex, midx >= 0, midx < Int(state.editParams.mask_count) {
                                let pending = activeMaskStroke
                                activeMaskStroke = []
                                let currentCount = Int(state.editParams.maskLayer(at: midx).stroke_count)
                                let remaining = max(0, Int(PC_MAX_MASK_STROKES) - currentCount)
                                let toCommit = subsample(pending, maxCount: remaining)
                                if !toCommit.isEmpty {
                                    state.updateParams({ p in
                                        for pt in toCommit {
                                            p.addMaskStroke(maskIndex: midx, x: pt.nx, y: pt.ny, radius: pt.r, feather: 0.45, erase: pt.erase)
                                        }
                                    }, commit: true)
                                    if state.showMaskOverlay { state.refreshMaskOverlay() }
                                }
                            } else if state.isDodgeBurnActive {
                                state.commitUndoSnapshot()
                            } else if state.isPickingWB {
                                state.pickWhiteBalance(at: nx, ny: ny)
                            } else if state.isPickingLensFocus {
                                state.updateParams({ p in
                                    p.enabled_tools |= UInt32(PC_TOOL_LENS_BLUR)
                                    p.lens_blur_focus_x = nx
                                    p.lens_blur_focus_y = ny
                                    p.lens_blur_focus_depth = -1
                                    if p.lens_blur_amount < 1 { p.lens_blur_amount = 45 }
                                }, commit: true)
                                state.isPickingLensFocus = false
                            } else if state.isPickingPointColor {
                                state.pickPointColor(nx: nx, ny: ny)
                            }
                        }
                )

            // 3. Passive AppKit mouse-move tracker (works before/during/after drags)
            CanvasCursorTracker { pos in
                cursorPos = pos
            }
            .allowsHitTesting(false)

            // 4. High-contrast 1:1 Retina cursor indicator
            if let pos = cursorPos {
                cursorView
                    .position(pos)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
    }

    @ViewBuilder
    private var cursorView: some View {
        if state.isErasingObjects {
            let d = screenDiameter(for: eraseRadiusNorm)
            ZStack {
                Circle()
                    .fill(Color.red.opacity(0.14))
                    .frame(width: d, height: d)
                Circle()
                    .stroke(Color.black.opacity(0.7), lineWidth: 3)
                    .frame(width: d, height: d)
                Circle()
                    .stroke(PCTheme.rejectRed, lineWidth: 1.5)
                    .frame(width: d, height: d)
                crosshairSymbol("plus", color: .white)
            }
        } else if state.isPaintingMask {
            let outerD = screenDiameter(for: maskRadiusNorm)
            let innerD = max(6, outerD * 0.62)
            let ringColor: Color = state.maskBrushErase ? PCTheme.accentBlue : PCTheme.rejectRed
            ZStack {
                Circle()
                    .stroke(Color.black.opacity(0.7), style: StrokeStyle(lineWidth: 3, dash: [5, 4]))
                    .frame(width: outerD, height: outerD)
                Circle()
                    .stroke(Color.white.opacity(0.9), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .frame(width: outerD, height: outerD)
                Circle()
                    .stroke(Color.black.opacity(0.7), lineWidth: 3)
                    .frame(width: innerD, height: innerD)
                Circle()
                    .stroke(ringColor, lineWidth: 1.5)
                    .frame(width: innerD, height: innerD)
                crosshairSymbol(state.maskBrushErase ? "minus" : "plus", color: .white)
            }
        } else if state.isDodgeBurnActive {
            let d = screenDiameter(for: dodgeBurnRadiusNorm)
            let ringColor: Color = state.dodgeBurnMode == 0 ? .white : (state.dodgeBurnMode == 1 ? PCTheme.accentWarm : PCTheme.rejectRed)
            let sym = state.dodgeBurnMode == 0 ? "plus" : (state.dodgeBurnMode == 1 ? "minus" : "xmark")
            ZStack {
                Circle()
                    .stroke(Color.black.opacity(0.7), lineWidth: 3)
                    .frame(width: d, height: d)
                Circle()
                    .stroke(ringColor, lineWidth: 1.5)
                    .frame(width: d, height: d)
                crosshairSymbol(sym, color: ringColor)
            }
        } else if state.isPickingLensFocus {
            ZStack {
                Circle()
                    .stroke(Color.black.opacity(0.7), lineWidth: 3)
                    .frame(width: 32, height: 32)
                Circle()
                    .stroke(PCTheme.accentWarm, lineWidth: 1.5)
                    .frame(width: 32, height: 32)
                reticleTicks(color: PCTheme.accentWarm, radius: 16)
                Image(systemName: "scope")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(PCTheme.accentWarm)
                    .shadow(color: .black.opacity(0.85), radius: 2)
            }
        } else if state.isPickingWB || state.isPickingPointColor {
            let outerColor: Color = state.isPickingWB ? PCTheme.accentWarm : .white
            ZStack {
                Circle()
                    .stroke(Color.black.opacity(0.7), lineWidth: 3)
                    .frame(width: 28, height: 28)
                Circle()
                    .stroke(outerColor, lineWidth: 1.5)
                    .frame(width: 28, height: 28)
                Circle()
                    .stroke(Color.black.opacity(0.7), lineWidth: 2.5)
                    .frame(width: 8, height: 8)
                Circle()
                    .stroke(Color.white, lineWidth: 1.2)
                    .frame(width: 8, height: 8)
                reticleTicks(color: outerColor, radius: 14)
            }
        }
    }

    private func crosshairSymbol(_ name: String, color: Color) -> some View {
        Image(systemName: name)
            .font(.system(size: 10, weight: .bold))
            .foregroundColor(color)
            .shadow(color: .black.opacity(0.9), radius: 1.5)
    }

    private func reticleTicks(color: Color, radius: CGFloat) -> some View {
        ZStack {
            Rectangle().fill(color).frame(width: 1.5, height: 5).offset(y: -(radius + 2.5))
            Rectangle().fill(color).frame(width: 1.5, height: 5).offset(y: radius + 2.5)
            Rectangle().fill(color).frame(width: 5, height: 1.5).offset(x: -(radius + 2.5))
            Rectangle().fill(color).frame(width: 5, height: 1.5).offset(x: radius + 2.5)
        }
        .shadow(color: .black.opacity(0.8), radius: 1)
    }
}
