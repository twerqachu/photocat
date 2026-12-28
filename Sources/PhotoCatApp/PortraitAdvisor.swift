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
            let eyeAnchor = geom.lex >= geom.rex ? (geom.lex, geom.ley) : (geom.rex, geom.rey)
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

    var body: some View {
        if let report = state.portraitReport {
            let hasSuggestions = !report.suggestions.isEmpty
            let appliedCount = report.suggestions.filter { state.isPortraitSuggestionApplied($0) }.count
            let allApplied = hasSuggestions && appliedCount == report.suggestions.count
            let faceCount = max(1, report.faces.count)
            let clampedIdx = activeFaceIndex % faceCount

            HStack(spacing: 6) {
                if let onZoomToFace {
                    Button(action: onZoomToFace) {
                        HStack(spacing: 4) {
                            Image(systemName: isZoomedOnFace ? "arrow.down.right.and.arrow.up.left" : "viewfinder")
                                .font(.system(size: 10, weight: .semibold))
                            Text(faceCount > 1 ? "Face \(clampedIdx + 1)/\(faceCount)" : "Face")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundColor(isZoomedOnFace ? .black : PCTheme.accentWarm)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(isZoomedOnFace ? PCTheme.accentWarm : PCTheme.accentWarmSoft)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .pointingHand()
                    .help(faceCount > 1 ? "Zoom to next detected face" : "Zoom to detected face")
                }

                if hasSuggestions {
                    if onZoomToFace != nil {
                        PCHairline(vertical: true).frame(height: 12)
                    }
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(PCTheme.accentWarm)
                        Text("Portrait · \(report.suggestions.count)")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(.white)
                    }

                    PCHairline(vertical: true).frame(height: 12)

                    if !allApplied {
                        Button {
                            state.applyAllPortraitSuggestions()
                        } label: {
                            Text("Apply All")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.black)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(PCTheme.accentWarm)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .pointingHand()
                    } else {
                        Text("Applied")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(PCTheme.pickGreen)
                    }

                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            state.showPortraitAnnotations.toggle()
                        }
                    } label: {
                        Image(systemName: state.showPortraitAnnotations ? "eye.fill" : "eye.slash")
                            .font(.system(size: 10.5))
                            .foregroundColor(state.showPortraitAnnotations ? PCTheme.textPrimary : PCTheme.textMuted)
                            .frame(width: 20, height: 20)
                            .background(Circle().fill(Color.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    .pointingHand()
                    .help(state.showPortraitAnnotations ? "Hide Portrait Annotations" : "Show Portrait Annotations")
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Capsule().fill(.ultraThinMaterial))
            .background(Capsule().fill(Color.black.opacity(0.55)))
            .overlay(Capsule().stroke(PCTheme.accentWarm.opacity(0.35), lineWidth: 1))
            .shadow(color: .black.opacity(0.42), radius: 8, y: 2)
        }
    }
}

// MARK: - Canvas Callout Annotations Overlay

struct PortraitAnnotationsOverlay: View {
    @EnvironmentObject var state: AppState
    let frameSize: CGSize

    private struct LaidOutPill: Identifiable {
        let suggestion: PortraitSuggestion
        let anchorPoint: CGPoint
        let pillCenter: CGPoint
        let edgePoint: CGPoint
        var id: String { suggestion.id }
    }

    private func layoutPills(for report: PortraitReport) -> [LaidOutPill] {
        let f = report.face
        let w = frameSize.width
        let h = frameSize.height
        guard w > 80, h > 80 else { return [] }

        let faceLeft = CGFloat(f.fx) * w
        let faceRight = CGFloat(f.fx + f.fw) * w
        let faceMidX = (faceLeft + faceRight) * 0.5

        let pillW: CGFloat = 148
        let pillHalfW: CGFloat = pillW * 0.5
        let minSpacingY: CGFloat = 34
        let topBound: CGFloat = 46
        let botBound: CGFloat = max(topBound + 20, h - 54)

        var leftItems: [(PortraitSuggestion, CGPoint)] = []
        var rightItems: [(PortraitSuggestion, CGPoint)] = []

        for s in report.suggestions {
            let ax = s.anchorX * w
            let ay = s.anchorY * h
            if ax <= faceMidX {
                leftItems.append((s, CGPoint(x: ax, y: ay)))
            } else {
                rightItems.append((s, CGPoint(x: ax, y: ay)))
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

            let targetX: CGFloat
            if onLeft {
                let ideal = faceLeft - 18 - pillHalfW
                targetX = max(pillHalfW + 8, min(ideal, w - pillHalfW - 8))
            } else {
                let ideal = faceRight + 18 + pillHalfW
                targetX = min(w - pillHalfW - 8, max(ideal, pillHalfW + 8))
            }

            return sorted.enumerated().map { idx, pair in
                let center = CGPoint(x: targetX, y: ys[idx])
                let edgeX = onLeft ? (center.x + pillHalfW - 2) : (center.x - pillHalfW + 2)
                return LaidOutPill(
                    suggestion: pair.0,
                    anchorPoint: pair.1,
                    pillCenter: center,
                    edgePoint: CGPoint(x: edgeX, y: center.y)
                )
            }
        }

        return placeSide(leftItems, onLeft: true) + placeSide(rightItems, onLeft: false)
    }

    var body: some View {
        if state.showPortraitAnnotations, let report = state.portraitReport, !report.suggestions.isEmpty {
            let laidOut = layoutPills(for: report)
            let blemishesApplied = state.isPortraitSuggestionApplied(report.suggestions.first(where: { $0.kind == .blemishes }) ?? PortraitSuggestion(kind: .blemishes, title: "", anchorX: 0, anchorY: 0, suggestedAmount: 0, spotCount: 0))
            let hovered = state.hoveredPortraitSuggestion
            let minDim = min(frameSize.width, frameSize.height)

            ZStack {
                // Hover zone highlight ellipses for non-spot tools
                if let hKind = hovered, hKind != .blemishes {
                    zoneHighlight(for: hKind, face: report.face)
                }

                // Hairline leader lines connecting callout pills to anchors
                Canvas { ctx, _ in
                    for item in laidOut {
                        let applied = state.isPortraitSuggestionApplied(item.suggestion)
                        let isHot = (hovered == item.suggestion.kind)
                        var path = Path()
                        path.move(to: item.edgePoint)
                        let midX = (item.edgePoint.x + item.anchorPoint.x) * 0.5
                        path.addLine(to: CGPoint(x: midX, y: item.edgePoint.y))
                        path.addLine(to: item.anchorPoint)

                        let strokeColor: Color = applied
                            ? PCTheme.pickGreen.opacity(isHot ? 0.95 : 0.65)
                            : PCTheme.accentWarm.opacity(isHot ? 0.95 : 0.60)
                        ctx.stroke(path, with: .color(strokeColor), lineWidth: isHot ? 1.5 : 1.0)

                        let dotR: CGFloat = isHot ? 3.5 : 2.5
                        let dotRect = CGRect(
                            x: item.anchorPoint.x - dotR,
                            y: item.anchorPoint.y - dotR,
                            width: dotR * 2,
                            height: dotR * 2
                        )
                        ctx.fill(Path(ellipseIn: dotRect), with: .color(strokeColor))
                    }
                }
                .allowsHitTesting(false)

                // Individual blemish rings (clickable to toggle each spot)
                ForEach(Array(report.blemishSpots.enumerated()), id: \.offset) { idx, spot in
                    let isHot = (hovered == .blemishes)
                    let active = state.isBlemishSpotApplied(spot)
                    let r = max(6, CGFloat(spot.radius) * minDim * 1.15)
                    let px = CGFloat(spot.x) * frameSize.width
                    let py = CGFloat(spot.y) * frameSize.height

                    if !blemishesApplied || !active || isHot {
                        Button {
                            state.toggleBlemishSpot(spot)
                        } label: {
                            Circle()
                                .strokeBorder(
                                    active ? PCTheme.pickGreen.opacity(0.85) : PCTheme.accentWarm.opacity(isHot ? 0.95 : 0.72),
                                    style: StrokeStyle(lineWidth: isHot ? 1.6 : 1.1, dash: active ? [] : [2.5, 2])
                                )
                                .background(Circle().fill(isHot ? PCTheme.accentWarm.opacity(0.14) : Color.clear))
                                .frame(width: r * 2, height: r * 2)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .pointingHand()
                        .position(x: px, y: py)
                        .help(active ? "Blemish healed — click to undo" : "Click to remove blemish #\(idx + 1)")
                    }
                }

                // Callout pills outside face bounding box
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
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(.white)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4.5)
                        .background(Capsule().fill(.ultraThinMaterial))
                        .background(Capsule().fill(Color.black.opacity(isHot ? 0.78 : 0.60)))
                        .overlay(
                            Capsule().stroke(
                                applied ? PCTheme.pickGreen.opacity(0.65) : PCTheme.accentWarm.opacity(isHot ? 0.9 : 0.45),
                                lineWidth: 1
                            )
                        )
                        .shadow(color: .black.opacity(0.45), radius: 6, y: 2)
                    }
                    .buttonStyle(.plain)
                    .pointingHand()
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
            .frame(width: frameSize.width, height: frameSize.height)
        }
    }

    @ViewBuilder
    private func zoneHighlight(for kind: PortraitSuggestionKind, face f: pc_face_geom_t) -> some View {
        let w = frameSize.width
        let h = frameSize.height
        switch kind {
        case .eyes:
            Group {
                Ellipse()
                    .stroke(PCTheme.accentWarm.opacity(0.65), lineWidth: 1.2)
                    .frame(width: CGFloat(f.lerx * 2.5) * w, height: CGFloat(f.lery * 2.7) * h)
                    .position(x: CGFloat(f.lex) * w, y: CGFloat(f.ley) * h)
                Ellipse()
                    .stroke(PCTheme.accentWarm.opacity(0.65), lineWidth: 1.2)
                    .frame(width: CGFloat(f.rerx * 2.5) * w, height: CGFloat(f.rery * 2.7) * h)
                    .position(x: CGFloat(f.rex) * w, y: CGFloat(f.rey) * h)
            }
            .allowsHitTesting(false)
        case .undereye:
            Group {
                Ellipse()
                    .stroke(PCTheme.accentWarm.opacity(0.55), style: StrokeStyle(lineWidth: 1.1, dash: [3, 2]))
                    .frame(width: CGFloat(f.lerx * 2.35) * w, height: CGFloat(f.lery * 1.8) * h)
                    .position(x: CGFloat(f.lex) * w, y: CGFloat(f.ley + f.lery * 1.9) * h)
                Ellipse()
                    .stroke(PCTheme.accentWarm.opacity(0.55), style: StrokeStyle(lineWidth: 1.1, dash: [3, 2]))
                    .frame(width: CGFloat(f.rerx * 2.35) * w, height: CGFloat(f.rery * 1.8) * h)
                    .position(x: CGFloat(f.rex) * w, y: CGFloat(f.rey + f.rery * 1.9) * h)
            }
            .allowsHitTesting(false)
        case .skin, .faceLight:
            Ellipse()
                .stroke(PCTheme.accentWarm.opacity(0.45), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                .frame(width: CGFloat(f.fw * 0.92) * w, height: CGFloat(f.fh * 1.02) * h)
                .position(x: CGFloat(f.fx + f.fw * 0.5) * w, y: CGFloat(f.fy + f.fh * 0.5) * h)
                .allowsHitTesting(false)
        case .blemishes:
            EmptyView()
        }
    }
}
