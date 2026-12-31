import AppKit
import CPhotoCatCore
import Metal
import MetalKit
import QuartzCore
import SwiftUI

struct RenderedZoomROI: @unchecked Sendable {
    let id: UInt64
    let rect: CGRect // normalized 0..1 top-left origin in displayed (cropped) proxy space
    let image: CGImage
    let scale: CGFloat
}

@MainActor
final class ZoomTileStore: ObservableObject {
    @Published var activeROI: RenderedZoomROI?
    @Published var isLoading: Bool = false
    @Published var isFullDetailReady: Bool = false
    @Published var isSuppressed: Bool = false

    private var photoID: Int64?
    private var photoPath: String?
    private var isRaw: Bool = false
    private var zoomSource: ManagedZoomSource?

    private var editRevision: UInt64 = 0
    private var nextROIID: UInt64 = 0
    private var cachedEditRevision: UInt64 = 0
    private var cachedGeomKey: String = ""
    private var cachedShowClipping: Bool = false
    private var cachedShowFocusMask: Bool = false

    private var debounceTask: Task<Void, Never>?

    private var lastScale: CGFloat = 1.0
    private var lastOffset: CGSize = .zero
    private var lastCanvasSize: CGSize = .zero
    private var lastFitSize: CGSize = .zero
    private var lastProxyRendered: ManagedImage?
    private var lastParams: pc_edit_params_t = .makeDefault()
    private var lastApplyCrop: Bool = true
    private var lastShowClipping: Bool = false
    private var lastShowFocusMask: Bool = false

    func reset(forPhotoID id: Int64?, path: String?, isRaw: Bool) {
        debounceTask?.cancel()
        debounceTask = nil

        let changedPhoto = (self.photoID != id || self.photoPath != path)
        self.photoID = id
        self.photoPath = path
        self.isRaw = isRaw

        if changedPhoto {
            self.zoomSource = nil
        }
        self.editRevision &+= 1
        self.cachedEditRevision = self.editRevision
        self.cachedGeomKey = ""
        if activeROI != nil { activeROI = nil }
        if isLoading { isLoading = false }
        if isFullDetailReady { isFullDetailReady = false }
        if isSuppressed { isSuppressed = false }
        lastProxyRendered = nil
        lastScale = 1.0
        lastOffset = .zero
    }

    func releaseFullResMemory() {
        debounceTask?.cancel()
        debounceTask = nil
        zoomSource = nil
        cachedGeomKey = ""
        if activeROI != nil { activeROI = nil }
        if isLoading { isLoading = false }
        if isFullDetailReady { isFullDetailReady = false }
    }

    func invalidateEdits(isInteractive: Bool, proxyRendered: ManagedImage? = nil, params: pc_edit_params_t? = nil) {
        if let proxyRendered { lastProxyRendered = proxyRendered }
        if let params { lastParams = params }

        if isInteractive {
            if !isSuppressed { isSuppressed = true }
            debounceTask?.cancel()
            debounceTask = nil
            if isLoading { isLoading = false }
            if isFullDetailReady { isFullDetailReady = false }
            return
        }

        if isSuppressed { isSuppressed = false }
        editRevision &+= 1
        debounceTask?.cancel()
        debounceTask = nil
        if isFullDetailReady { isFullDetailReady = false }

        if lastScale > 1.25 && lastCanvasSize.width > 0 && lastFitSize.width > 0 {
            updateViewport(
                scale: lastScale,
                offset: lastOffset,
                canvasSize: lastCanvasSize,
                fitSize: lastFitSize,
                proxyRendered: lastProxyRendered,
                params: lastParams,
                applyCrop: lastApplyCrop,
                showClipping: lastShowClipping,
                showFocusMask: lastShowFocusMask
            )
        } else if activeROI != nil {
            activeROI = nil
        }
    }

    private func hasUnsupportedGeometry(for p: pc_edit_params_t) -> Bool {
        let cropOn = (p.enabled_tools & UInt32(PC_TOOL_CROP)) != 0
        if cropOn {
            if abs(p.straighten) > 0.01 || (p.rotate_steps & 3) != 0 || p.flip_h != 0 || p.flip_v != 0 {
                return true
            }
        }
        // Drawn in coordinates of the whole photo, so a detail crop would get them in the wrong place
        if ((p.enabled_tools & UInt32(PC_TOOL_MASKS)) != 0 && p.mask_count > 0) ||
            ((p.enabled_tools & UInt32(PC_TOOL_ERASE)) != 0 && p.erase_stroke_count > 0) ||
            ((p.enabled_tools & UInt32(PC_TOOL_LENS_BLUR)) != 0 && p.lens_blur_amount > 0.01) {
            return true
        }
        let devOn = (p.enabled_tools & UInt32(PC_TOOL_DEVELOP)) != 0
        if devOn {
            if p.optics_auto_profile != 0 || abs(p.optics_distortion) > 0.01 || abs(p.optics_devignette) > 0.01 || abs(p.optics_ca) > 0.01 ||
                abs(p.transform_vertical) > 0.01 || abs(p.transform_horizontal) > 0.01 || abs(p.transform_aspect) > 0.01 {
                return true
            }
        }
        return false
    }

    private func cropRect(for p: pc_edit_params_t, applyCrop: Bool) -> CGRect {
        guard applyCrop && (p.enabled_tools & UInt32(PC_TOOL_CROP)) != 0 else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        let cx = CGFloat(min(max(p.crop_x, 0), 0.99))
        let cy = CGFloat(min(max(p.crop_y, 0), 0.99))
        let cw = CGFloat(min(max(p.crop_w, 0.01), 1.0 - Float(cx)))
        let ch = CGFloat(min(max(p.crop_h, 0.01), 1.0 - Float(cy)))
        return CGRect(x: cx, y: cy, width: cw, height: ch)
    }

    private func geometryKey(for p: pc_edit_params_t, applyCrop: Bool) -> String {
        let cr = cropRect(for: p, applyCrop: applyCrop)
        return String(format: "%.4f_%.4f_%.4f_%.4f", cr.origin.x, cr.origin.y, cr.size.width, cr.size.height)
    }

    private func visibleNormRect(
        scale: CGFloat,
        offset: CGSize,
        canvasSize: CGSize,
        fitSize: CGSize
    ) -> CGRect? {
        guard fitSize.width > 1, fitSize.height > 1, canvasSize.width > 1, canvasSize.height > 1 else {
            return nil
        }
        let halfC_W = canvasSize.width * 0.5
        let halfC_H = canvasSize.height * 0.5
        let halfF_W = fitSize.width * 0.5
        let halfF_H = fitSize.height * 0.5

        let visX0 = ((-halfC_W - offset.width) / scale) + halfF_W
        let visX1 = ((halfC_W - offset.width) / scale) + halfF_W
        let visY0 = ((-halfC_H - offset.height) / scale) + halfF_H
        let visY1 = ((halfC_H - offset.height) / scale) + halfF_H

        let u0 = min(max(visX0 / fitSize.width, 0), 1)
        let u1 = min(max(visX1 / fitSize.width, 0), 1)
        let v0 = min(max(visY0 / fitSize.height, 0), 1)
        let v1 = min(max(visY1 / fitSize.height, 0), 1)

        guard u1 > u0 + 1e-4, v1 > v0 + 1e-4 else { return nil }
        return CGRect(x: u0, y: v0, width: u1 - u0, height: v1 - v0)
    }

    private func expandWithCushion(_ vis: CGRect, fraction: CGFloat = 0.20) -> CGRect {
        let px = vis.width * fraction
        let py = vis.height * fraction
        let x0 = max(0, vis.minX - px)
        let y0 = max(0, vis.minY - py)
        let x1 = min(1, vis.maxX + px)
        let y1 = min(1, vis.maxY + py)
        return CGRect(x: x0, y: y0, width: max(1e-3, x1 - x0), height: max(1e-3, y1 - y0))
    }

    func updateViewport(
        scale: CGFloat,
        offset: CGSize,
        canvasSize: CGSize,
        fitSize: CGSize,
        proxyRendered: ManagedImage?,
        params: pc_edit_params_t,
        applyCrop: Bool,
        showClipping: Bool,
        showFocusMask: Bool
    ) {
        let prevScale = lastScale
        let prevCanvasSize = lastCanvasSize
        let prevFitSize = lastFitSize

        lastScale = scale
        lastOffset = offset
        lastCanvasSize = canvasSize
        lastFitSize = fitSize
        lastProxyRendered = proxyRendered
        lastParams = params
        lastApplyCrop = applyCrop
        lastShowClipping = showClipping
        lastShowFocusMask = showFocusMask

        guard !isSuppressed, scale > 1.25, let path = photoPath, let pid = photoID else {
            debounceTask?.cancel()
            debounceTask = nil
            if isLoading { isLoading = false }
            if isFullDetailReady { isFullDetailReady = false }
            if scale <= 1.05 && activeROI != nil {
                activeROI = nil
            }
            return
        }

        if hasUnsupportedGeometry(for: params) {
            debounceTask?.cancel()
            debounceTask = nil
            if activeROI != nil { activeROI = nil }
            if isLoading { isLoading = false }
            if isFullDetailReady { isFullDetailReady = false }
            return
        }

        guard let visRect = visibleNormRect(
            scale: scale,
            offset: offset,
            canvasSize: canvasSize,
            fitSize: fitSize
        ) else { return }

        let gKey = geometryKey(for: params, applyCrop: applyCrop)
        let reqEditRev = editRevision
        let scaleChangedDown = scale < prevScale - 0.01

        // 0ms cache hit when panning inside 20% cushion with < 15% scale change,
        // or while zooming out if the existing higher-res ROI still covers the viewport
        if let roi = activeROI,
           cachedEditRevision == reqEditRev,
           cachedGeomKey == gKey,
           cachedShowClipping == showClipping,
           cachedShowFocusMask == showFocusMask {
            let eps: CGFloat = 1e-4
            let covers =
                roi.rect.minX <= visRect.minX + eps &&
                roi.rect.minY <= visRect.minY + eps &&
                roi.rect.maxX >= visRect.maxX - eps &&
                roi.rect.maxY >= visRect.maxY - eps
            let scaleDelta = abs(scale - roi.scale) / max(roi.scale, 1e-4)
            let reusableOnZoomOut = scaleChangedDown && roi.scale >= scale && roi.scale <= scale * 2.2
            if covers && (scaleDelta < 0.15 || reusableOnZoomOut) {
                if isLoading { isLoading = false }
                if !isFullDetailReady { isFullDetailReady = true }
                return
            }
        }

        let paddedVis = expandWithCushion(visRect, fraction: 0.20)
        let cr = cropRect(for: params, applyCrop: applyCrop)
        let srcRect = CGRect(
            x: cr.origin.x + paddedVis.origin.x * cr.size.width,
            y: cr.origin.y + paddedVis.origin.y * cr.size.height,
            width: paddedVis.size.width * cr.size.width,
            height: paddedVis.size.height * cr.size.height
        )

        let backing = NSScreen.main?.backingScaleFactor ?? 2.0
        let canvasLong = max(canvasSize.width, canvasSize.height)
        let outMaxDim = max(1024, min(2800, Int((canvasLong * backing * 1.25).rounded())))

        let sizeOnlyChanged = abs(scale - prevScale) < 0.001
            && (canvasSize != prevCanvasSize || fitSize != prevFitSize)
        let debounceMs: Int = (scaleChangedDown || sizeOnlyChanged) ? 140 : 95

        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(debounceMs))
            guard let self, !Task.isCancelled, self.photoID == pid, self.editRevision == reqEditRev else { return }

            if !self.isLoading { self.isLoading = true }

            let src: ManagedZoomSource?
            if let existing = self.zoomSource {
                src = existing
            } else {
                let opened = await Task.detached(priority: .userInitiated) {
                    ManagedZoomSource.open(path: path)
                }.value
                guard !Task.isCancelled, self.photoID == pid, self.editRevision == reqEditRev else { return }
                guard let opened else {
                    self.isLoading = false
                    return
                }
                self.zoomSource = opened
                src = opened
            }

            guard let validSrc = src else {
                self.isLoading = false
                return
            }

            let proxySnap = self.lastProxyRendered
            let paramsSnap = self.lastParams
            let clipSnap = self.lastShowClipping
            let focusSnap = self.lastShowFocusMask

            let cg: CGImage? = await Task.detached(priority: .userInitiated) {
                guard let roiImg = validSrc.decodeROI(normRect: srcRect, outMaxDim: outMaxDim) else {
                    return nil
                }
                return roiImg.renderZoomROICGImage(
                    proxyRendered: proxySnap,
                    params: paramsSnap,
                    normRect: paddedVis,
                    showClipping: clipSnap,
                    showFocusMask: focusSnap
                )
            }.value

            guard !Task.isCancelled, self.photoID == pid, self.editRevision == reqEditRev else { return }

            if let cg {
                self.nextROIID &+= 1
                self.activeROI = RenderedZoomROI(id: self.nextROIID, rect: paddedVis, image: cg, scale: scale)
                self.cachedEditRevision = reqEditRev
                self.cachedGeomKey = gKey
                self.cachedShowClipping = clipSnap
                self.cachedShowFocusMask = focusSnap
                self.isFullDetailReady = true
            }
            self.isLoading = false
        }
    }
}

// MARK: - Zero-Overhead GPU CALayer + Metal Pixel-Resolve Single-ROI Overlay

final class ZoomTileHostView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class ZoomResolveMTKView: MTKView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct ZoomTileLayerView: NSViewRepresentable {
    let activeROI: RenderedZoomROI?
    let fitSize: CGSize
    let canvasSize: CGSize
    let scale: CGFloat
    let offset: CGSize

    static func layerFrame(
        for normRect: CGRect,
        fitSize: CGSize,
        canvasSize: CGSize,
        scale: CGFloat,
        offset: CGSize,
        isGeometryFlipped: Bool
    ) -> CGRect {
        let scaledW = fitSize.width * scale
        let scaledH = fitSize.height * scale
        let imgLeft = (canvasSize.width - scaledW) * 0.5 + offset.width
        let imgTop = (canvasSize.height - scaledH) * 0.5 + offset.height
        let screenX = imgLeft + normRect.minX * scaledW
        let screenY = imgTop + normRect.minY * scaledH
        let screenW = normRect.width * scaledW
        let screenH = normRect.height * scaledH
        let y = isGeometryFlipped ? screenY : (canvasSize.height - (screenY + screenH))
        return CGRect(x: screenX, y: y, width: screenW, height: screenH)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> ZoomTileHostView {
        let view = ZoomTileHostView()
        view.wantsLayer = true
        view.layer?.masksToBounds = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        return view
    }

    func updateNSView(_ nsView: ZoomTileHostView, context: Context) {
        guard let root = nsView.layer, fitSize.width > 1, fitSize.height > 1,
              canvasSize.width > 1, canvasSize.height > 1 else { return }
        let coord = context.coordinator
        let flipped = root.isGeometryFlipped

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        guard let roi = activeROI else {
            coord.cancelAnimation()
            coord.roiLayer?.isHidden = true
            coord.presentedROIID = 0
            coord.presentedROIRect = nil
            coord.presentedROIScale = 1.0
            CATransaction.commit()
            return
        }

        let layer: CALayer
        if let existing = coord.roiLayer {
            layer = existing
        } else {
            let nl = CALayer()
            nl.contentsGravity = .resize
            nl.minificationFilter = .trilinear
            nl.magnificationFilter = .nearest
            nl.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
            nl.zPosition = 0
            root.addSublayer(nl)
            coord.roiLayer = nl
            layer = nl
        }

        let newFrame = Self.layerFrame(
            for: roi.rect,
            fitSize: fitSize,
            canvasSize: canvasSize,
            scale: scale,
            offset: offset,
            isGeometryFlipped: flipped
        )
        coord.latestFrame = newFrame

        if roi.id == coord.presentedROIID {
            // Settled: static CALayer tracks pan/zoom at 0% GPU shader cost
            layer.isHidden = false
            layer.magnificationFilter = .nearest
            layer.frame = newFrame
            if (layer.contents as AnyObject?) !== (roi.image as AnyObject?) {
                layer.contents = roi.image
            }
            coord.hideResolveView()
        } else if roi.id == coord.animatingROIID {
            let moved =
                abs(newFrame.width - coord.resolveStartFrame.width) > 1.0 ||
                abs(newFrame.height - coord.resolveStartFrame.height) > 1.0 ||
                abs(newFrame.origin.x - coord.resolveStartFrame.origin.x) > 1.0 ||
                abs(newFrame.origin.y - coord.resolveStartFrame.origin.y) > 1.0
            if moved {
                // Never resize MTKView mid-pinch/pan; promote directly to CALayer to eliminate drawable flicker
                coord.commitROIToLayer(roi, frame: newFrame)
            } else if let prevRect = coord.presentedROIRect, coord.presentedROIID != 0 {
                layer.isHidden = false
                layer.frame = Self.layerFrame(
                    for: prevRect,
                    fitSize: fitSize,
                    canvasSize: canvasSize,
                    scale: scale,
                    offset: offset,
                    isGeometryFlipped: flipped
                )
            } else {
                layer.isHidden = true
            }
        } else {
            // Only play the Metal crystalline resolve shader on settled zoom-in
            let isZoomingOut = (coord.presentedROIID != 0 && roi.scale < coord.presentedROIScale - 0.01)
            let scaleMoved = abs(scale - roi.scale) / max(roi.scale, 1e-4) > 0.04
            if isZoomingOut || scaleMoved {
                coord.commitROIToLayer(roi, frame: newFrame)
            } else if coord.startResolve(roi: roi, frame: newFrame, in: nsView) {
                if let prevRect = coord.presentedROIRect, coord.presentedROIID != 0 {
                    layer.isHidden = false
                    layer.frame = Self.layerFrame(
                        for: prevRect,
                        fitSize: fitSize,
                        canvasSize: canvasSize,
                        scale: scale,
                        offset: offset,
                        isGeometryFlipped: flipped
                    )
                } else {
                    layer.isHidden = true
                }
            } else {
                coord.commitROIToLayer(roi, frame: newFrame)
            }
        }

        CATransaction.commit()
    }

    static func dismantleNSView(_ nsView: ZoomTileHostView, coordinator: Coordinator) {
        coordinator.cancelAnimation()
        coordinator.resolveView?.removeFromSuperview()
        coordinator.resolveView = nil
        coordinator.roiLayer?.removeFromSuperlayer()
        coordinator.roiLayer = nil
    }

    final class Coordinator: NSObject, MTKViewDelegate {
        var roiLayer: CALayer?
        var resolveView: ZoomResolveMTKView?
        var presentedROIID: UInt64 = 0
        var presentedROIRect: CGRect?
        var presentedROIScale: CGFloat = 1.0
        var animatingROIID: UInt64 = 0
        var latestFrame: CGRect = .zero
        var resolveStartFrame: CGRect = .zero

        private var pendingROI: RenderedZoomROI?
        private var roiTexture: MTLTexture?
        private var seed: Float = 0
        private var aspect: Float = 1.5
        private var invTexW: Float = 1.0 / 1024.0
        private var invTexH: Float = 1.0 / 1024.0
        private var startTime: CFTimeInterval = 0
        private let duration: CFTimeInterval = 0.24

        private func ensureResolveView(in host: NSView) -> ZoomResolveMTKView? {
            if let existing = resolveView { return existing }
            guard let device = FilterWashMetalEngine.shared.device else { return nil }
            let view = ZoomResolveMTKView(frame: .zero, device: device)
            view.colorPixelFormat = .bgra8Unorm
            view.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            view.framebufferOnly = true
            view.preferredFramesPerSecond = 120
            view.enableSetNeedsDisplay = false
            view.clearColor = MTLClearColorMake(0, 0, 0, 0)
            view.wantsLayer = true
            view.layer?.isOpaque = false
            view.layer?.backgroundColor = NSColor.clear.cgColor
            view.layer?.zPosition = 10
            view.isPaused = true
            view.isHidden = true
            view.delegate = self
            host.addSubview(view)
            resolveView = view
            return view
        }

        func commitROIToLayer(_ roi: RenderedZoomROI, frame: CGRect) {
            roiLayer?.magnificationFilter = .nearest
            roiLayer?.frame = frame
            roiLayer?.contents = roi.image
            roiLayer?.isHidden = false
            presentedROIID = roi.id
            presentedROIRect = roi.rect
            presentedROIScale = roi.scale
            hideResolveView()
        }

        func startResolve(roi: RenderedZoomROI, frame: CGRect, in host: NSView) -> Bool {
            guard frame.width >= 2, frame.height >= 2, frame.width <= 4096, frame.height <= 4096 else {
                return false
            }
            let engine = FilterWashMetalEngine.shared
            guard engine.isZoomResolveAvailable,
                  let tex = engine.makeTexture(from: roi.image),
                  let view = ensureResolveView(in: host) else {
                return false
            }

            pendingROI = roi
            animatingROIID = roi.id
            roiTexture = tex
            seed = Float(roi.id % 1024) * 0.173 + 0.31
            aspect = Float(roi.image.width) / Float(max(1, roi.image.height))
            invTexW = 1.0 / Float(max(1, roi.image.width))
            invTexH = 1.0 / Float(max(1, roi.image.height))
            resolveStartFrame = frame
            latestFrame = frame
            startTime = CACurrentMediaTime()

            view.isPaused = true
            view.frame = frame
            // Draw transparent frame 0 into the newly sized drawable before unhiding to avoid stale flashes
            view.draw()
            view.isHidden = false
            view.isPaused = false
            return true
        }

        func hideResolveView() {
            if let v = resolveView {
                v.isPaused = true
                v.isHidden = true
            }
            roiTexture = nil
            pendingROI = nil
            animatingROIID = 0
        }

        func cancelAnimation() {
            hideResolveView()
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            guard animatingROIID != 0,
                  let roiTexture,
                  let pipeline = FilterWashMetalEngine.shared.zoomResolvePipelineState,
                  let sampler = FilterWashMetalEngine.shared.nearestSamplerState,
                  let queue = FilterWashMetalEngine.shared.commandQueue,
                  let rpd = view.currentRenderPassDescriptor,
                  let drawable = view.currentDrawable,
                  let cmdBuf = queue.makeCommandBuffer(),
                  let encoder = cmdBuf.makeRenderCommandEncoder(descriptor: rpd) else {
                return
            }

            let elapsed = CACurrentMediaTime() - startTime
            let progress = min(max(Float(elapsed / duration), 0.0), 1.0)
            var uniforms = ZoomResolveUniforms(
                progress: progress,
                seed: seed,
                aspect: aspect,
                invTexW: invTexW,
                invTexH: invTexH
            )

            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentTexture(roiTexture, index: 0)
            encoder.setFragmentSamplerState(sampler, index: 0)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ZoomResolveUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()

            cmdBuf.present(drawable)
            cmdBuf.commit()

            if elapsed >= duration {
                if let finishedROI = pendingROI {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    commitROIToLayer(finishedROI, frame: latestFrame)
                    CATransaction.commit()
                } else {
                    hideResolveView()
                }
            }
        }
    }
}
