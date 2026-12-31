import AppKit
import CPhotoCatCore
import SwiftUI
import Vision

enum PortraitSuggestionKind: String, Identifiable, Hashable {
    case blemishes
    case eyes
    case undereye
    case skin
    case faceLight

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .blemishes: return "sparkles"
        case .eyes: return "eye"
        case .undereye: return "moon.stars"
        case .skin: return "drop.fill"
        case .faceLight: return "sun.max.fill"
        }
    }
}

struct PortraitSuggestion: Identifiable, Hashable {
    let kind: PortraitSuggestionKind
    let title: String
    let anchorX: CGFloat // 0..1 normalized top-left origin
    let anchorY: CGFloat
    let suggestedAmount: Float
    let spotCount: Int

    var id: String { kind.rawValue }
}

struct PortraitReport {
    let face: pc_face_geom_t
    let faces: [pc_face_geom_t]
    let blemishSpots: [pc_heal_spot_t]
    let blemishConfidences: [Float]
    let suggestions: [PortraitSuggestion]
    let eyeDimness: Float
    let undereyeDarkness: Float
    let skinUnevenness: Float
    let faceUnderexposure: Float
}

extension PortraitReport {
    /// Findings are made on the whole photo; this is where they are once it is cropped, rotated and lens-corrected.
    /// Suggestions about something outside the frame are left out.
    func placed(in params: pc_edit_params_t, photoSize: PhotoSize) -> PortraitReport {
        withUnsafePointer(to: params) { p in
            func face(_ f: pc_face_geom_t) -> pc_face_geom_t {
                var f = f
                pc_edit_params_place_face(p, photoSize.width, photoSize.height, &f)
                return f
            }
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                var fx = Float(x), fy = Float(y)
                pc_edit_params_place_point(p, photoSize.width, photoSize.height, &fx, &fy)
                return CGPoint(x: CGFloat(fx), y: CGFloat(fy))
            }
            let frame = CGRect(x: 0, y: 0, width: 1, height: 1)
            var carrier = params
            carrier.setHealSpots(blemishSpots)
            carrier.followGeometry(from: nil, photoSize: photoSize)
            let spots = carrier.healSpots
            let firstVisible = spots.first { frame.contains(CGPoint(x: CGFloat($0.x), y: CGFloat($0.y))) }

            let shown = suggestions.compactMap { s -> PortraitSuggestion? in
                var at = point(s.anchorX, s.anchorY)
                if s.kind == .blemishes {
                    guard let spot = firstVisible else { return nil }
                    if !frame.contains(at) { at = CGPoint(x: CGFloat(spot.x), y: CGFloat(spot.y)) }
                }
                guard frame.contains(at) else { return nil }
                return PortraitSuggestion(kind: s.kind, title: s.title, anchorX: at.x, anchorY: at.y,
                                          suggestedAmount: s.suggestedAmount, spotCount: s.spotCount)
            }
            return PortraitReport(
                face: face(self.face), faces: faces.map(face), blemishSpots: spots,
                blemishConfidences: blemishConfidences, suggestions: shown,
                eyeDimness: eyeDimness, undereyeDarkness: undereyeDarkness,
                skinUnevenness: skinUnevenness, faceUnderexposure: faceUnderexposure
            )
        }
    }

    var visibleFaces: [pc_face_geom_t] {
        faces.filter { (0...1).contains($0.fx + $0.fw * 0.5) && (0...1).contains($0.fy + $0.fh * 0.5) }
    }
}

extension pc_edit_params_t {
    var healSpots: [pc_heal_spot_t] {
        let count = max(0, min(Int(heal_spot_count), Int(PC_MAX_HEAL_SPOTS)))
        return withUnsafeBytes(of: heal_spots) { Array($0.bindMemory(to: pc_heal_spot_t.self).prefix(count)) }
    }

    mutating func setHealSpots(_ spots: [pc_heal_spot_t]) {
        let count = min(spots.count, Int(PC_MAX_HEAL_SPOTS))
        withUnsafeMutableBytes(of: &heal_spots) { raw in
            let base = raw.bindMemory(to: pc_heal_spot_t.self)
            for i in 0..<count { base[i] = spots[i] }
        }
        heal_spot_count = Int32(count)
    }
}

enum PortraitAdvisor {
    static func analyze(cgImage: CGImage, managedImage: ManagedImage) -> PortraitReport? {
        let request = VNDetectFaceLandmarksRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }

        guard let detectedFaces = request.results, !detectedFaces.isEmpty else { return nil }
        let sortedFaces = detectedFaces
            .filter { max($0.boundingBox.width, $0.boundingBox.height) >= 0.025 }
            .sorted { ($0.boundingBox.width * $0.boundingBox.height) > ($1.boundingBox.width * $1.boundingBox.height) }
            .prefix(12)
        guard let best = sortedFaces.first else { return nil }

        let allFaceGeoms: [pc_face_geom_t] = sortedFaces.map { face in
            let bb = face.boundingBox
            var g = pc_face_geom_t()
            g.valid = 1
            g.fx = Float(bb.origin.x)
            g.fy = Float(1.0 - (bb.origin.y + bb.height))
            g.fw = Float(bb.width)
            g.fh = Float(bb.height)
            return g
        }

        let bbox = best.boundingBox

        // Convert Vision bottom-left bbox to top-left normalized [0, 1]
        var geom = pc_face_geom_t()
        geom.valid = 1
        geom.fx = Float(bbox.origin.x)
        geom.fy = Float(1.0 - (bbox.origin.y + bbox.height))
        geom.fw = Float(bbox.width)
        geom.fh = Float(bbox.height)

        func ellipse(from region: VNFaceLandmarkRegion2D?, fallbackX: Float, fallbackY: Float, fallbackRx: Float, fallbackRy: Float) -> (Float, Float, Float, Float) {
            guard let region, region.pointCount >= 3 else {
                return (fallbackX, fallbackY, fallbackRx, fallbackRy)
            }
            var minX = Float.greatestFiniteMagnitude
            var maxX = -Float.greatestFiniteMagnitude
            var minY = Float.greatestFiniteMagnitude
            var maxY = -Float.greatestFiniteMagnitude
            for pt in region.normalizedPoints {
                let ix = Float(bbox.origin.x + pt.x * bbox.width)
                let iy = Float(1.0 - (bbox.origin.y + pt.y * bbox.height))
                if ix < minX { minX = ix }
                if ix > maxX { maxX = ix }
                if iy < minY { minY = iy }
                if iy > maxY { maxY = iy }
            }
            let cx = (minX + maxX) * 0.5
            let cy = (minY + maxY) * 0.5
            let rx = max((maxX - minX) * 0.5, geom.fw * 0.04)
            let ry = max((maxY - minY) * 0.5, geom.fh * 0.025)
            return (cx, cy, rx, ry)
        }

        let lm = best.landmarks
        let le = ellipse(from: lm?.leftEye,
                         fallbackX: geom.fx + geom.fw * 0.32, fallbackY: geom.fy + geom.fh * 0.38,
                         fallbackRx: geom.fw * 0.11, fallbackRy: geom.fh * 0.05)
        let re = ellipse(from: lm?.rightEye,
                         fallbackX: geom.fx + geom.fw * 0.68, fallbackY: geom.fy + geom.fh * 0.38,
                         fallbackRx: geom.fw * 0.11, fallbackRy: geom.fh * 0.05)
        let mo = ellipse(from: lm?.outerLips,
                         fallbackX: geom.fx + geom.fw * 0.50, fallbackY: geom.fy + geom.fh * 0.76,
                         fallbackRx: geom.fw * 0.18, fallbackRy: geom.fh * 0.07)
        let no = ellipse(from: lm?.nose,
                         fallbackX: geom.fx + geom.fw * 0.50, fallbackY: geom.fy + geom.fh * 0.56,
                         fallbackRx: geom.fw * 0.11, fallbackRy: geom.fh * 0.10)

        geom.lex = le.0; geom.ley = le.1; geom.lerx = le.2; geom.lery = le.3
        geom.rex = re.0; geom.rey = re.1; geom.rerx = re.2; geom.rery = re.3
        geom.mx = mo.0; geom.my = mo.1; geom.mrx = mo.2; geom.mry = mo.3
        geom.nx = no.0; geom.ny = no.1; geom.nrx = no.2; geom.nry = no.3

        guard let analysis = managedImage.analyzePortrait(face: geom) else { return nil }

        let count = max(0, min(Int(analysis.blemish_count), Int(PC_MAX_HEAL_SPOTS)))
        var spots: [pc_heal_spot_t] = []
        var confs: [Float] = []
        if count > 0 {
            var tmpSpots = analysis.blemishes
            var tmpConfs = analysis.blemish_confidence
            withUnsafePointer(to: &tmpSpots) { ptr in
                let buf = UnsafeRawPointer(ptr).assumingMemoryBound(to: pc_heal_spot_t.self)
                for i in 0..<count {
                    spots.append(buf[i])
                }
            }
            withUnsafePointer(to: &tmpConfs) { ptr in
                let buf = UnsafeRawPointer(ptr).assumingMemoryBound(to: Float.self)
                for i in 0..<count {
                    confs.append(buf[i])
                }
            }
        }

        var suggestions: [PortraitSuggestion] = []

        if count > 0 {
            let lead = spots[0]
            let title = count == 1 ? "Remove 1 blemish" : "Remove \(count) blemishes"
            suggestions.append(PortraitSuggestion(
                kind: .blemishes,
                title: title,
                anchorX: CGFloat(lead.x),
                anchorY: CGFloat(lead.y),
                suggestedAmount: 100,
                spotCount: count
            ))
        }

        if analysis.eye_dimness > 0.22 {
            let useLeftEye = geom.lex >= geom.rex
            let eyeAnchor = useLeftEye
                ? (min(0.98, geom.lex + geom.lerx * 1.15), geom.ley)
                : (min(0.98, geom.rex + geom.rerx * 1.15), geom.rey)
            suggestions.append(PortraitSuggestion(
                kind: .eyes,
                title: "Brighten eyes",
                anchorX: CGFloat(eyeAnchor.0),
                anchorY: CGFloat(eyeAnchor.1),
                suggestedAmount: min(75, max(35, (analysis.eye_dimness * 90).rounded())),
                spotCount: 0
            ))
        }

        if analysis.undereye_darkness > 0.26 {
            let ueAnchor = geom.lex <= geom.rex ? (geom.lex, geom.ley + geom.lery * 1.9) : (geom.rex, geom.rey + geom.rery * 1.9)
            suggestions.append(PortraitSuggestion(
                kind: .undereye,
                title: "Soften under-eye",
                anchorX: CGFloat(ueAnchor.0),
                anchorY: CGFloat(ueAnchor.1),
                suggestedAmount: min(70, max(30, (analysis.undereye_darkness * 85).rounded())),
                spotCount: 0
            ))
        }

        if analysis.skin_unevenness > 0.26 {
            let cheekX = geom.fx + geom.fw * 0.28
            let cheekY = geom.fy + geom.fh * 0.62
            suggestions.append(PortraitSuggestion(
                kind: .skin,
                title: "Even skin tone",
                anchorX: CGFloat(cheekX),
                anchorY: CGFloat(cheekY),
                suggestedAmount: min(65, max(25, (analysis.skin_unevenness * 75).rounded())),
                spotCount: 0
            ))
        }

        if analysis.face_underexposure > 0.25 && suggestions.count < 4 {
            suggestions.append(PortraitSuggestion(
                kind: .faceLight,
                title: "Lift face light",
                anchorX: CGFloat(geom.fx + geom.fw * 0.50),
                anchorY: CGFloat(geom.fy + geom.fh * 0.18),
                suggestedAmount: min(65, max(25, (analysis.face_underexposure * 80).rounded())),
                spotCount: 0
            ))
        }

        var primaryFaces = allFaceGeoms
        if !primaryFaces.isEmpty { primaryFaces[0] = geom }

        return PortraitReport(
            face: geom,
            faces: primaryFaces,
            blemishSpots: spots,
            blemishConfidences: confs,
            suggestions: Array(suggestions.prefix(4)),
            eyeDimness: analysis.eye_dimness,
            undereyeDarkness: analysis.undereye_darkness,
            skinUnevenness: analysis.skin_unevenness,
            faceUnderexposure: analysis.face_underexposure
        )
    }
}

// MARK: - Top-Right Portrait Toggle Pill

struct PortraitHUDTogglePill: View {
    @EnvironmentObject var state: AppState
    var isZoomedOnFace: Bool = false
    var activeFaceIndex: Int = 0
    var onZoomToFace: (() -> Void)? = nil

    private var revertIconButton: some View {
        Button {
            state.resetPortraitSuggestions()
        } label: {
            Image(systemName: "arrow.counterclockwise")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(PCTheme.rejectRed)
                .frame(width: 22, height: 22)
                .background(Circle().fill(PCTheme.rejectRed.opacity(0.16)))
                .overlay(Circle().strokeBorder(PCTheme.rejectRed.opacity(0.38), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .pointingHand()
        .help("Revert Portrait Retouch")
    }

    var body: some View {
        if let report = state.portraitReport {
            let hasSuggestions = !report.suggestions.isEmpty
            let appliedCount = report.suggestions.filter { state.isPortraitSuggestionApplied($0) }.count
            let allApplied = hasSuggestions && appliedCount == report.suggestions.count
            let hasAnyApplied = appliedCount > 0 || state.editParams.isToolModified(UInt32(PC_TOOL_PORTRAIT))
            let faceCount = max(1, report.faces.count)
            let clampedIdx = activeFaceIndex % faceCount

            HStack(spacing: 4) {
                if let onZoomToFace {
                    Button(action: onZoomToFace) {
                        if faceCount > 1 {
                            HStack(spacing: 3) {
                                Image(systemName: isZoomedOnFace ? "arrow.down.right.and.arrow.up.left" : "viewfinder")
                                    .font(.system(size: 10, weight: .semibold))
                                Text("\(clampedIdx + 1)/\(faceCount)")
                                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            }
                            .foregroundColor(isZoomedOnFace ? PCTheme.accentForeground : PCTheme.accentWarm)
                            .padding(.horizontal, 7)
                            .frame(height: 22)
                            .background(isZoomedOnFace ? PCTheme.accentWarm : PCTheme.accentWarmSoft)
                            .clipShape(Capsule())
                        } else {
                            Image(systemName: isZoomedOnFace ? "arrow.down.right.and.arrow.up.left" : "viewfinder")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(isZoomedOnFace ? PCTheme.accentForeground : PCTheme.accentWarm)
                                .frame(width: 22, height: 22)
                                .background(Circle().fill(isZoomedOnFace ? PCTheme.accentWarm : PCTheme.accentWarmSoft))
                        }
                    }
                    .buttonStyle(.plain)
                    .pointingHand()
                    .help(faceCount > 1 ? "Zoom to next detected face (\(clampedIdx + 1)/\(faceCount))" : "Zoom to detected face")
                }

                if hasSuggestions {
                    if !allApplied {
                        Button {
                            state.applyAllPortraitSuggestions()
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 10, weight: .semibold))
                                Text("\(report.suggestions.count)")
                                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                            }
                            .foregroundColor(PCTheme.accentForeground)
                            .padding(.horizontal, 7)
                            .frame(height: 22)
                            .background(PCTheme.accentWarm)
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .pointingHand()
                        .help("Apply \(report.suggestions.count) Portrait Suggestions")
                    } else {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(PCTheme.pickGreen)
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(PCTheme.pickGreen.opacity(0.16)))
                            .help("Portrait Suggestions Applied")
                    }

                    if hasAnyApplied {
                        revertIconButton
                    }

                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            state.showPortraitAnnotations.toggle()
                        }
                    } label: {
                        Image(systemName: state.showPortraitAnnotations ? "eye.fill" : "eye.slash")
                            .font(.system(size: 10.5))
                            .foregroundColor(state.showPortraitAnnotations ? PCTheme.textPrimary : PCTheme.textMuted)
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(Color.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    .pointingHand()
                    .help(state.showPortraitAnnotations ? "Hide Annotations" : "Show Annotations")
                } else if hasAnyApplied {
                    revertIconButton
                }
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 4)
            .background(Capsule().fill(.ultraThinMaterial))
            .background(Capsule().fill(Color.black.opacity(0.55)))
            .overlay(Capsule().strokeBorder(PCTheme.accentWarm.opacity(0.32), lineWidth: 1))
            .shadow(color: .black.opacity(0.42), radius: 8, y: 2)
        }
    }
}

// MARK: - Screen-Space Canvas Callout Annotations Overlay

struct PortraitAnnotationsOverlay: View {
    @EnvironmentObject var state: AppState
    let canvasSize: CGSize
    let fitSize: CGSize
    let scale: CGFloat
    let offset: CGSize

    static func imageToScreen(
        nx: CGFloat,
        ny: CGFloat,
        canvasSize: CGSize,
        fitSize: CGSize,
        scale: CGFloat,
        offset: CGSize
    ) -> CGPoint {
        let scaledW = fitSize.width * scale
        let scaledH = fitSize.height * scale
        let imgLeft = (canvasSize.width - scaledW) * 0.5 + offset.width
        let imgTop = (canvasSize.height - scaledH) * 0.5 + offset.height
        return CGPoint(x: imgLeft + nx * scaledW, y: imgTop + ny * scaledH)
    }

    static func pillWidth(for title: String) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        let textWidth = (title as NSString).size(withAttributes: [.font: font]).width
        return min(190, max(88, ceil(textWidth + 44)))
    }

    private struct LaidOutPill: Identifiable {
        let suggestion: PortraitSuggestion
        let anchorPoint: CGPoint
        let pillCenter: CGPoint
        let edgePoint: CGPoint
        let pillWidth: CGFloat
        let onLeft: Bool
        var id: String { suggestion.id }
    }

    private func layoutPills(for report: PortraitReport) -> [LaidOutPill] {
        let f = report.face
        let cw = canvasSize.width
        let ch = canvasSize.height
        guard cw > 80, ch > 80, fitSize.width > 1, fitSize.height > 1 else { return [] }

        let faceTL = Self.imageToScreen(
            nx: CGFloat(f.fx), ny: CGFloat(f.fy),
            canvasSize: canvasSize, fitSize: fitSize, scale: scale, offset: offset
        )
        let faceBR = Self.imageToScreen(
            nx: CGFloat(f.fx + f.fw), ny: CGFloat(f.fy + f.fh),
            canvasSize: canvasSize, fitSize: fitSize, scale: scale, offset: offset
        )
        let faceLeft = faceTL.x
        let faceRight = faceBR.x
        let faceMidX = (faceLeft + faceRight) * 0.5

        let minSpacingY: CGFloat = 32
        let topBound: CGFloat = 56
        let botBound: CGFloat = max(topBound + 24, ch - 68)

        var leftItems: [(PortraitSuggestion, CGPoint)] = []
        var rightItems: [(PortraitSuggestion, CGPoint)] = []

        for s in report.suggestions {
            let pt = Self.imageToScreen(
                nx: s.anchorX, ny: s.anchorY,
                canvasSize: canvasSize, fitSize: fitSize, scale: scale, offset: offset
            )
            // Skip anchors scrolled outside the visible canvas
            if pt.x < -12 || pt.x > cw + 12 || pt.y < -12 || pt.y > ch + 12 {
                continue
            }
            if pt.x <= faceMidX {
                leftItems.append((s, pt))
            } else {
                rightItems.append((s, pt))
            }
        }

        // Balance if one side has > 2 items and the other side has space
        if rightItems.count > 2 && leftItems.count < 2 {
            let moved = rightItems.removeLast()
            leftItems.append(moved)
        } else if leftItems.count > 2 && rightItems.count < 2 {
            let moved = leftItems.removeLast()
            rightItems.append(moved)
        }

        func placeSide(_ items: [(PortraitSuggestion, CGPoint)], onLeft: Bool) -> [LaidOutPill] {
            guard !items.isEmpty else { return [] }
            let sorted = items.sorted { $0.1.y < $1.1.y }
            var ys = sorted.map { min(max($0.1.y, topBound), botBound) }

            for i in 1..<ys.count {
                if ys[i] - ys[i - 1] < minSpacingY {
                    ys[i] = ys[i - 1] + minSpacingY
                }
            }
            if let last = ys.last, last > botBound {
                let shift = last - botBound
                ys = ys.map { max(topBound, $0 - shift) }
            }

            return sorted.enumerated().map { idx, pair in
                let pw = Self.pillWidth(for: pair.0.title)
                let halfW = pw * 0.5
                let minX = halfW + 14
                let maxX = max(minX, cw - halfW - 14)
                let targetX: CGFloat
                if onLeft {
                    let ideal = faceLeft - 20 - halfW
                    targetX = max(minX, min(ideal, maxX))
                } else {
                    let ideal = faceRight + 20 + halfW
                    targetX = min(maxX, max(ideal, minX))
                }
                let center = CGPoint(x: targetX, y: ys[idx])
                let edgeX = onLeft ? (center.x + halfW) : (center.x - halfW)
                return LaidOutPill(
                    suggestion: pair.0,
                    anchorPoint: pair.1,
                    pillCenter: center,
                    edgePoint: CGPoint(x: edgeX, y: center.y),
                    pillWidth: pw,
                    onLeft: onLeft
                )
            }
        }

        return placeSide(leftItems, onLeft: true) + placeSide(rightItems, onLeft: false)
    }

    var body: some View {
        if state.showPortraitAnnotations, let report = state.framedPortraitReport, !report.suggestions.isEmpty {
            let laidOut = layoutPills(for: report)
            let blemishesApplied = state.isPortraitSuggestionApplied(
                report.suggestions.first(where: { $0.kind == .blemishes })
                    ?? PortraitSuggestion(kind: .blemishes, title: "", anchorX: 0, anchorY: 0, suggestedAmount: 0, spotCount: 0)
            )
            let hovered = state.hoveredPortraitSuggestion
            let zoomed = scale > 1.35
            let cw = canvasSize.width
            let ch = canvasSize.height
            let minScaledDim = min(fitSize.width, fitSize.height) * scale

            ZStack {
                // Screen-space crisp hover zone highlight ellipses for non-spot tools
                if let hKind = hovered, hKind != .blemishes {
                    zoneHighlight(for: hKind, face: report.face)
                }

                // Hairline leader lines with dark backing and hollow reticle rings
                Canvas { ctx, _ in
                    for item in laidOut {
                        let applied = state.isPortraitSuggestionApplied(item.suggestion)
                        let isHot = (hovered == item.suggestion.kind)
                        let ringR: CGFloat = isHot ? 4.0 : 3.0
                        let stopDist = ringR + 0.5

                        let dx = item.anchorPoint.x - item.edgePoint.x
                        let stub = min(16, abs(dx) * 0.4) * (dx >= 0 ? 1 : -1)
                        let elbow = CGPoint(x: item.edgePoint.x + stub, y: item.edgePoint.y)
                        let vx = item.anchorPoint.x - elbow.x
                        let vy = item.anchorPoint.y - elbow.y
                        let dist = hypot(vx, vy)
                        let lineEnd: CGPoint = dist > stopDist
                            ? CGPoint(
                                x: item.anchorPoint.x - (vx / dist) * stopDist,
                                y: item.anchorPoint.y - (vy / dist) * stopDist
                            )
                            : item.anchorPoint

                        var path = Path()
                        path.move(to: item.edgePoint)
                        path.addLine(to: elbow)
                        if dist > stopDist {
                            path.addLine(to: lineEnd)
                        }

                        let strokeStyle = StrokeStyle(
                            lineWidth: isHot ? 1.4 : 1.0,
                            lineCap: .round,
                            lineJoin: .round
                        )
                        let shadowStyle = StrokeStyle(
                            lineWidth: isHot ? 2.6 : 2.0,
                            lineCap: .round,
                            lineJoin: .round
                        )
                        let baseOpacity: Double = isHot ? 0.95 : (zoomed ? 0.45 : 0.65)
                        let strokeColor: Color = applied
                            ? PCTheme.pickGreen.opacity(baseOpacity)
                            : PCTheme.accentWarm.opacity(baseOpacity)
                        let shadowColor = Color.black.opacity(zoomed ? 0.38 : 0.45)

                        ctx.stroke(path, with: .color(shadowColor), style: shadowStyle)
                        ctx.stroke(path, with: .color(strokeColor), style: strokeStyle)

                        let ringRect = CGRect(
                            x: item.anchorPoint.x - ringR,
                            y: item.anchorPoint.y - ringR,
                            width: ringR * 2,
                            height: ringR * 2
                        )
                        let ringPath = Path(ellipseIn: ringRect)
                        ctx.stroke(ringPath, with: .color(shadowColor), lineWidth: 2.2)
                        ctx.stroke(ringPath, with: .color(strokeColor), lineWidth: isHot ? 1.4 : 1.15)
                    }
                }
                .allowsHitTesting(false)

                // Individual blemish rings (screen-space crisp 1.1pt stroke, clickable to toggle each spot)
                ForEach(Array(report.blemishSpots.enumerated()), id: \.offset) { idx, spot in
                    let isHot = (hovered == .blemishes)
                    let active = state.isBlemishSpotApplied(spot)
                    let pt = Self.imageToScreen(
                        nx: CGFloat(spot.x), ny: CGFloat(spot.y),
                        canvasSize: canvasSize, fitSize: fitSize, scale: scale, offset: offset
                    )
                    let inBounds = pt.x >= -40 && pt.x <= cw + 40 && pt.y >= -40 && pt.y <= ch + 40
                    let r = max(6, min(52, CGFloat(spot.radius) * minScaledDim * 1.15))

                    if inBounds && (!blemishesApplied || !active || isHot) {
                        let ringOpacity: Double = isHot ? 0.95 : (zoomed ? 0.55 : 0.75)
                        Button {
                            state.toggleBlemishSpot(spot)
                        } label: {
                            Circle()
                                .strokeBorder(
                                    active ? PCTheme.pickGreen.opacity(ringOpacity) : PCTheme.accentWarm.opacity(ringOpacity),
                                    style: StrokeStyle(lineWidth: isHot ? 1.5 : 1.1, dash: active ? [] : [3, 2])
                                )
                                .background(Circle().fill(isHot ? PCTheme.accentWarm.opacity(0.12) : Color.clear))
                                .frame(width: r * 2, height: r * 2)
                                .shadow(color: .black.opacity(0.42), radius: 1.5)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .pointingHand()
                        .position(pt)
                        .help(active ? "Blemish healed — click to undo" : "Click to remove blemish #\(idx + 1)")
                    }
                }

                // Callout pills positioned in screen space with constant Retina sharpness
                ForEach(laidOut) { item in
                    let applied = state.isPortraitSuggestionApplied(item.suggestion)
                    let isHot = (hovered == item.suggestion.kind)
                    Button {
                        state.togglePortraitSuggestion(item.suggestion)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: applied ? "checkmark.circle.fill" : item.suggestion.kind.icon)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(applied ? PCTheme.pickGreen : PCTheme.accentWarm)
                            Text(item.suggestion.title)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(.white)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 9)
                        .frame(width: item.pillWidth, height: 24)
                        .background(Capsule().fill(.ultraThinMaterial))
                        .background(Capsule().fill(Color.black.opacity(isHot ? 0.78 : 0.62)))
                        .overlay(
                            Capsule().stroke(
                                applied ? PCTheme.pickGreen.opacity(0.70) : PCTheme.accentWarm.opacity(isHot ? 0.92 : 0.48),
                                lineWidth: 1
                            )
                        )
                        .shadow(color: .black.opacity(0.42), radius: 5, y: 2)
                    }
                    .buttonStyle(.plain)
                    .pointingHand()
                    .opacity(isHot || !zoomed ? 1.0 : 0.86)
                    .position(item.pillCenter)
                    .onHover { inside in
                        if inside {
                            state.hoveredPortraitSuggestion = item.suggestion.kind
                        } else if state.hoveredPortraitSuggestion == item.suggestion.kind {
                            state.hoveredPortraitSuggestion = nil
                        }
                    }
                }
            }
            .frame(width: cw, height: ch)
            .clipped()
        }
    }

    @ViewBuilder
    private func zoneHighlight(for kind: PortraitSuggestionKind, face f: pc_face_geom_t) -> some View {
        let scaledW = fitSize.width * scale
        let scaledH = fitSize.height * scale
        let strokeStyle = StrokeStyle(lineWidth: 1.1, dash: [4, 3])
        switch kind {
        case .eyes:
            Group {
                Ellipse()
                    .stroke(PCTheme.accentWarm.opacity(0.70), style: strokeStyle)
                    .frame(width: CGFloat(f.lerx * 2.5) * scaledW, height: CGFloat(f.lery * 2.7) * scaledH)
                    .position(Self.imageToScreen(nx: CGFloat(f.lex), ny: CGFloat(f.ley), canvasSize: canvasSize, fitSize: fitSize, scale: scale, offset: offset))
                Ellipse()
                    .stroke(PCTheme.accentWarm.opacity(0.70), style: strokeStyle)
                    .frame(width: CGFloat(f.rerx * 2.5) * scaledW, height: CGFloat(f.rery * 2.7) * scaledH)
                    .position(Self.imageToScreen(nx: CGFloat(f.rex), ny: CGFloat(f.rey), canvasSize: canvasSize, fitSize: fitSize, scale: scale, offset: offset))
            }
            .shadow(color: .black.opacity(0.45), radius: 1.5)
            .allowsHitTesting(false)
        case .undereye:
            Group {
                Ellipse()
                    .stroke(PCTheme.accentWarm.opacity(0.62), style: strokeStyle)
                    .frame(width: CGFloat(f.lerx * 2.35) * scaledW, height: CGFloat(f.lery * 1.8) * scaledH)
                    .position(Self.imageToScreen(nx: CGFloat(f.lex), ny: CGFloat(f.ley + f.lery * 1.9), canvasSize: canvasSize, fitSize: fitSize, scale: scale, offset: offset))
                Ellipse()
                    .stroke(PCTheme.accentWarm.opacity(0.62), style: strokeStyle)
                    .frame(width: CGFloat(f.rerx * 2.35) * scaledW, height: CGFloat(f.rery * 1.8) * scaledH)
                    .position(Self.imageToScreen(nx: CGFloat(f.rex), ny: CGFloat(f.rey + f.rery * 1.9), canvasSize: canvasSize, fitSize: fitSize, scale: scale, offset: offset))
            }
            .shadow(color: .black.opacity(0.45), radius: 1.5)
            .allowsHitTesting(false)
        case .skin, .faceLight:
            Ellipse()
                .stroke(PCTheme.accentWarm.opacity(0.55), style: strokeStyle)
                .frame(width: CGFloat(f.fw * 0.92) * scaledW, height: CGFloat(f.fh * 1.02) * scaledH)
                .position(Self.imageToScreen(nx: CGFloat(f.fx + f.fw * 0.5), ny: CGFloat(f.fy + f.fh * 0.5), canvasSize: canvasSize, fitSize: fitSize, scale: scale, offset: offset))
                .shadow(color: .black.opacity(0.45), radius: 1.5)
                .allowsHitTesting(false)
        case .blemishes:
            EmptyView()
        }
    }
}
