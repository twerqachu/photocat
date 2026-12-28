import CPhotoCatCore
import SwiftUI

struct HistogramView: View {
    let histogram: HistogramData
    var showClipping: Bool = false
    var onToggleClipping: (() -> Void)? = nil

    @State private var isHovering = false

    var body: some View {
        ZStack {
            Canvas { ctx, size in
                let w = size.width
                let h = size.height
                let maxV = max(Float(histogram.maxCount), 1)

                // Subtle tonal-zone grid lines (Blacks / Shadows / Midtones / Highlights / Whites)
                for frac in [0.20, 0.40, 0.60, 0.80] {
                    var gp = Path()
                    gp.move(to: CGPoint(x: w * frac, y: 0))
                    gp.addLine(to: CGPoint(x: w * frac, y: h))
                    ctx.stroke(gp, with: .color(.white.opacity(0.055)), lineWidth: 1)
                }

                func drawChannel(_ bins: [UInt32], color: Color, fillAlpha: Double, strokeAlpha: Double) {
                    guard bins.count == 256 else { return }
                    var path = Path()
                    path.move(to: CGPoint(x: 0, y: h))
                    for i in 0..<256 {
                        let x = CGFloat(i) / 255.0 * w
                        let v = min(Float(bins[i]) / maxV, 1.0)
                        let y = h - CGFloat(powf(v, 0.72)) * (h - 8)
                        path.addLine(to: CGPoint(x: x, y: y))
                    }
                    path.addLine(to: CGPoint(x: w, y: h))
                    path.closeSubpath()
                    ctx.fill(path, with: .color(color.opacity(fillAlpha)))
                    ctx.stroke(path, with: .color(color.opacity(strokeAlpha)), lineWidth: 0.9)
                }

                drawChannel(histogram.luma, color: .white, fillAlpha: 0.14, strokeAlpha: 0.45)
                drawChannel(histogram.b, color: Color(red: 0.30, green: 0.56, blue: 1.0), fillAlpha: 0.22, strokeAlpha: 0.65)
                drawChannel(histogram.g, color: Color(red: 0.28, green: 0.88, blue: 0.46), fillAlpha: 0.20, strokeAlpha: 0.65)
                drawChannel(histogram.r, color: Color(red: 1.0, green: 0.34, blue: 0.34), fillAlpha: 0.22, strokeAlpha: 0.65)
            }

            // Clickable corner clipping warning triangles
            VStack {
                HStack {
                    clipTriangle(
                        color: .blue,
                        active: histogram.shadowClipPct > 0.2 || showClipping,
                        isWarn: histogram.shadowClipPct > 0.2,
                        helpText: String(format: "Shadow clipping: %.1f%% · Click to toggle overlay (J)", histogram.shadowClipPct)
                    )
                    Spacer()
                    clipTriangle(
                        color: .red,
                        active: histogram.highlightClipPct > 0.2 || showClipping,
                        isWarn: histogram.highlightClipPct > 0.2,
                        helpText: String(format: "Highlight clipping: %.1f%% · Click to toggle overlay (J)", histogram.highlightClipPct)
                    )
                }
                .padding(5)

                Spacer()

                if isHovering {
                    HStack {
                        Text("BLK")
                        Spacer()
                        Text("SHD")
                        Spacer()
                        Text("MID")
                        Spacer()
                        Text("HIL")
                        Spacer()
                        Text("WHT")
                    }
                    .font(.system(size: 7.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.42))
                    .padding(.horizontal, 6)
                    .padding(.bottom, 3)
                    .transition(.opacity)
                }
            }
        }
        .background(PCTheme.canvasBg)
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(showClipping ? PCTheme.accentBlue.opacity(0.45) : PCTheme.borderSubtle, lineWidth: 1)
        )
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.14)) {
                isHovering = hovering
            }
        }
    }

    @ViewBuilder
    private func clipTriangle(color: Color, active: Bool, isWarn: Bool, helpText: String) -> some View {
        let tri = Path { p in
            p.move(to: CGPoint(x: 5, y: 0))
            p.addLine(to: CGPoint(x: 10, y: 9))
            p.addLine(to: CGPoint(x: 0, y: 9))
            p.closeSubpath()
        }
        .fill(isWarn ? color : Color.white.opacity(active ? 0.35 : 0.14))
        .frame(width: 10, height: 9)
        .overlay(
            Path { p in
                p.move(to: CGPoint(x: 5, y: 0))
                p.addLine(to: CGPoint(x: 10, y: 9))
                p.addLine(to: CGPoint(x: 0, y: 9))
                p.closeSubpath()
            }
            .stroke(isWarn ? Color.white.opacity(0.55) : Color.clear, lineWidth: 0.7)
        )

        if let onToggleClipping {
            Button(action: onToggleClipping) {
                tri.padding(2).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(helpText)
        } else {
            tri.help(helpText)
        }
    }
}

struct ToneCurveView: View {
    @EnvironmentObject var state: AppState
    @State private var channel: Int = 0 // 0=RGB, 1=R, 2=G, 3=B
    @State private var activePoint: Int?
    @State private var hoveringPoint: Int?

    private var channelColor: Color {
        switch channel {
        case 1: return Color(red: 1.0, green: 0.38, blue: 0.38)
        case 2: return Color(red: 0.35, green: 0.92, blue: 0.50)
        case 3: return Color(red: 0.35, green: 0.65, blue: 1.0)
        default: return .white
        }
    }

    private func getPoint(_ i: Int) -> Float {
        switch channel {
        case 1: return getTuple5(state.editParams.curve_r, i)
        case 2: return getTuple5(state.editParams.curve_g, i)
        case 3: return getTuple5(state.editParams.curve_b, i)
        default: return getTuple5(state.editParams.curve_rgb, i)
        }
    }

    private func setPoint(_ i: Int, _ val: Float, commit: Bool) {
        let clamped = min(max(val, 0), 1)
        state.updateParams({ p in
            switch channel {
            case 1: setTuple5(&p.curve_r, i, clamped)
            case 2: setTuple5(&p.curve_g, i, clamped)
            case 3: setTuple5(&p.curve_b, i, clamped)
            default: setTuple5(&p.curve_rgb, i, clamped)
            }
        }, commit: commit)
    }

    /// Fritsch-Carlson monotonic cubic spline matching `pc_build_curve_lut` in pc_pipeline.c.
    private func sampleSpline(_ pts: [CGFloat], samples: Int = 64) -> [CGPoint] {
        let y = pts.map { Double($0) }
        let x: [Double] = [0.0, 0.25, 0.5, 0.75, 1.0]
        var d = [Double](repeating: 0, count: 4)
        for i in 0..<4 { d[i] = (y[i + 1] - y[i]) / 0.25 }
        var m = [Double](repeating: 0, count: 5)
        m[0] = d[0]
        m[4] = d[3]
        for i in 1..<4 {
            m[i] = (d[i - 1] * d[i] <= 0) ? 0 : 0.5 * (d[i - 1] + d[i])
        }
        for i in 0..<4 {
            if abs(d[i]) < 1e-6 {
                m[i] = 0; m[i + 1] = 0
            } else {
                let a = m[i] / d[i]
                let b = m[i + 1] / d[i]
                let s = a * a + b * b
                if s > 9.0 {
                    let t = 3.0 / sqrt(s)
                    m[i] = t * a * d[i]
                    m[i + 1] = t * b * d[i]
                }
            }
        }
        var out: [CGPoint] = []
        out.reserveCapacity(samples + 1)
        for i in 0...samples {
            let u = Double(i) / Double(samples)
            let seg = min(max(Int(u * 4.0), 0), 3)
            let t = (u - x[seg]) / 0.25
            let t2 = t * t, t3 = t2 * t
            let val = (2 * t3 - 3 * t2 + 1) * y[seg]
                + (t3 - 2 * t2 + t) * 0.25 * m[seg]
                + (-2 * t3 + 3 * t2) * y[seg + 1]
                + (t3 - t2) * 0.25 * m[seg + 1]
            out.append(CGPoint(x: u, y: min(max(val, 0), 1)))
        }
        return out
    }

    var body: some View {
        let pts = (0..<5).map { CGFloat(getPoint($0)) }
        let spline = sampleSpline(pts)

        VStack(spacing: 6) {
            HStack(spacing: 4) {
                ForEach([(0, "RGB", Color.white), (1, "R", Color(red: 1.0, green: 0.38, blue: 0.38)), (2, "G", Color(red: 0.35, green: 0.92, blue: 0.50)), (3, "B", Color(red: 0.35, green: 0.65, blue: 1.0))], id: \.0) { idx, label, col in
                    let active = channel == idx
                    Button {
                        channel = idx
                    } label: {
                        Text(label)
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(active ? .black : col.opacity(0.88))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(active ? col : PCTheme.elevatedBg)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                if let idx = activePoint {
                    let inV = Int((Double(idx) * 255.0 / 4.0).rounded())
                    let outV = Int((Double(getPoint(idx)) * 255.0).rounded())
                    Text("\(inV) → \(outV)")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(PCTheme.accentWarm)
                        .padding(.horizontal, 5)
                }
                Button("Reset") {
                    state.updateParams({ p in
                        let def: (Float, Float, Float, Float, Float) = (0, 0.25, 0.5, 0.75, 1.0)
                        switch channel {
                        case 1: p.curve_r = def
                        case 2: p.curve_g = def
                        case 3: p.curve_b = def
                        default: p.curve_rgb = def
                        }
                    }, commit: true)
                }
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(PCTheme.textMuted)
                .buttonStyle(.plain)
            }

            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height

                ZStack {
                    Canvas { ctx, size in
                        // Subtle luminance histogram silhouette behind curve
                        let bins = state.histogram.luma
                        if bins.count == 256 {
                            let maxV = max(Float(state.histogram.maxCount), 1)
                            var hp = Path()
                            hp.move(to: CGPoint(x: 0, y: size.height))
                            for i in 0..<256 {
                                let x = CGFloat(i) / 255.0 * size.width
                                let v = min(Float(bins[i]) / maxV, 1.0)
                                let y = size.height - CGFloat(powf(v, 0.78)) * (size.height - 6)
                                hp.addLine(to: CGPoint(x: x, y: y))
                            }
                            hp.addLine(to: CGPoint(x: size.width, y: size.height))
                            hp.closeSubpath()
                            ctx.fill(hp, with: .color(.white.opacity(0.06)))
                        }

                        // Grid
                        for frac in [0.25, 0.5, 0.75] {
                            var hp = Path()
                            hp.move(to: CGPoint(x: 0, y: size.height * frac))
                            hp.addLine(to: CGPoint(x: size.width, y: size.height * frac))
                            ctx.stroke(hp, with: .color(.white.opacity(0.07)), lineWidth: 1)

                            var vp = Path()
                            vp.move(to: CGPoint(x: size.width * frac, y: 0))
                            vp.addLine(to: CGPoint(x: size.width * frac, y: size.height))
                            ctx.stroke(vp, with: .color(.white.opacity(0.07)), lineWidth: 1)
                        }

                        // Diagonal reference
                        var diag = Path()
                        diag.move(to: CGPoint(x: 0, y: size.height))
                        diag.addLine(to: CGPoint(x: size.width, y: 0))
                        ctx.stroke(diag, with: .color(.white.opacity(0.16)), style: StrokeStyle(lineWidth: 1, dash: [3]))

                        // Smooth monotonic cubic spline matching C11 core
                        var cp = Path()
                        for (idx, p) in spline.enumerated() {
                            let pt = CGPoint(x: p.x * size.width, y: (1.0 - p.y) * size.height)
                            if idx == 0 { cp.move(to: pt) } else { cp.addLine(to: pt) }
                        }
                        ctx.stroke(cp, with: .color(channelColor.opacity(0.25)), lineWidth: 4.5)
                        ctx.stroke(cp, with: .color(channelColor), lineWidth: 1.8)
                    }

                    // 5 draggable control points (double-click to reset single point)
                    ForEach(0..<5, id: \.self) { i in
                        let px = CGFloat(i) * 0.25 * w
                        let py = (1.0 - pts[i]) * h
                        let isHot = activePoint == i || hoveringPoint == i

                        ZStack {
                            if isHot {
                                Circle()
                                    .fill(channelColor.opacity(0.26))
                                    .frame(width: 20, height: 20)
                            }
                            Circle()
                                .fill(isHot ? Color.white : channelColor)
                                .frame(width: isHot ? 11 : 9.5, height: isHot ? 11 : 9.5)
                                .overlay(Circle().stroke(Color.black.opacity(0.65), lineWidth: 1))
                                .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
                        }
                        .position(x: px, y: py)
                        .onHover { inside in
                            hoveringPoint = inside ? i : (hoveringPoint == i ? nil : hoveringPoint)
                        }
                        .onTapGesture(count: 2) {
                            setPoint(i, Float(i) * 0.25, commit: true)
                        }
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { g in
                                    activePoint = i
                                    let ny = 1.0 - Float(g.location.y / max(1, h))
                                    setPoint(i, ny, commit: false)
                                }
                                .onEnded { g in
                                    let ny = 1.0 - Float(g.location.y / max(1, h))
                                    setPoint(i, ny, commit: true)
                                    activePoint = nil
                                }
                        )
                        .help("Drag to adjust · Double-click to reset point")
                    }
                }
            }
            .frame(height: 128)
            .background(PCTheme.canvasBg)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(PCTheme.borderSubtle, lineWidth: 1))
        }
    }
}
