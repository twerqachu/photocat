import AppKit
import CPhotoCatCore
import QuartzCore
import SwiftUI

struct RenderedZoomROI: @unchecked Sendable {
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
        let devOn = (p.enabled_tools & UInt32(PC_TOOL_DEVELOP)) != 0
        if devOn {
            if abs(p.optics_distortion) > 0.01 || abs(p.optics_devignette) > 0.01 || abs(p.optics_ca) > 0.01 ||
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

        // 0ms cache hit when panning inside 20% cushion with < 25% scale change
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
            if covers && scaleDelta < 0.15 {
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

        let scaleChangedDown = scale < lastScale - 0.01
        let sizeOnlyChanged = abs(scale - lastScale) < 0.001
            && (canvasSize != lastCanvasSize || fitSize != lastFitSize)
        let debounceMs: Int = (scaleChangedDown || sizeOnlyChanged) ? 110 : 35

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
                self.activeROI = RenderedZoomROI(rect: paddedVis, image: cg, scale: scale)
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

// MARK: - Zero-Overhead GPU CALayer Single-ROI Overlay

final class ZoomTileHostView: NSView {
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

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        guard let roi = activeROI else {
            coord.roiLayer?.isHidden = true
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
            nl.magnificationFilter = .linear
            nl.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
            root.addSublayer(nl)
            coord.roiLayer = nl
            layer = nl
        }

        layer.isHidden = false
        layer.frame = Self.layerFrame(
            for: roi.rect,
            fitSize: fitSize,
            canvasSize: canvasSize,
            scale: scale,
            offset: offset,
            isGeometryFlipped: root.isGeometryFlipped
        )
        if (layer.contents as AnyObject?) !== (roi.image as AnyObject?) {
            layer.contents = roi.image
        }

        CATransaction.commit()
    }

    static func dismantleNSView(_ nsView: ZoomTileHostView, coordinator: Coordinator) {
        coordinator.roiLayer?.removeFromSuperlayer()
        coordinator.roiLayer = nil
    }

    final class Coordinator {
        var roiLayer: CALayer?
    }
}
