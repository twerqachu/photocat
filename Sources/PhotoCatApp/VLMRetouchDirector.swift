import AppKit
import CPhotoCatCore
import Foundation

struct VLMRetouchAdjustments: Codable, Equatable, Sendable {
    var exposure: Float = 0
    var contrast: Float = 0
    var highlights: Float = 0
    var shadows: Float = 0
    var whites: Float = 0
    var blacks: Float = 0
    var hdr_fusion: Float = 0
    var temperature: Float = 0
    var tint: Float = 0
    var saturation: Float = 0
    var vibrance: Float = 0
    var structure: Float = 0
    var sharpen: Float = 0
    var dehaze: Float = 0
    var golden_hour: Float = 0
    var accent: Float = 0
    var relight_near: Float = 0
    var relight_far: Float = 0
    var vignette: Float = 0
    var sc_midtones: Float = 0
    var portrait_blemishes: Bool = false
    var portrait_skin_smooth: Float = 0
    var portrait_eye_enhance: Float = 0
    var portrait_undereye: Float = 0
    var portrait_face_light: Float = 0

    init(
        exposure: Float = 0, contrast: Float = 0, highlights: Float = 0, shadows: Float = 0,
        whites: Float = 0, blacks: Float = 0, temperature: Float = 0, tint: Float = 0,
        saturation: Float = 0, vibrance: Float = 0, structure: Float = 0, sharpen: Float = 0,
        dehaze: Float = 0, golden_hour: Float = 0, accent: Float = 0,
        relight_near: Float = 0, relight_far: Float = 0, vignette: Float = 0, sc_midtones: Float = 0,
        portrait_blemishes: Bool = false, portrait_skin_smooth: Float = 0,
        portrait_eye_enhance: Float = 0, portrait_undereye: Float = 0, portrait_face_light: Float = 0,
        hdr_fusion: Float = 0
    ) {
        self.exposure = exposure; self.contrast = contrast; self.highlights = highlights
        self.shadows = shadows; self.whites = whites; self.blacks = blacks
        self.hdr_fusion = hdr_fusion
        self.temperature = temperature; self.tint = tint; self.saturation = saturation
        self.vibrance = vibrance; self.structure = structure; self.sharpen = sharpen
        self.dehaze = dehaze; self.golden_hour = golden_hour; self.accent = accent
        self.relight_near = relight_near; self.relight_far = relight_far
        self.vignette = vignette; self.sc_midtones = sc_midtones
        self.portrait_blemishes = portrait_blemishes; self.portrait_skin_smooth = portrait_skin_smooth
        self.portrait_eye_enhance = portrait_eye_enhance; self.portrait_undereye = portrait_undereye
        self.portrait_face_light = portrait_face_light
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        exposure = (try? c.decodeIfPresent(Float.self, forKey: .exposure)) ?? 0
        contrast = (try? c.decodeIfPresent(Float.self, forKey: .contrast)) ?? 0
        highlights = (try? c.decodeIfPresent(Float.self, forKey: .highlights)) ?? 0
        shadows = (try? c.decodeIfPresent(Float.self, forKey: .shadows)) ?? 0
        whites = (try? c.decodeIfPresent(Float.self, forKey: .whites)) ?? 0
        blacks = (try? c.decodeIfPresent(Float.self, forKey: .blacks)) ?? 0
        hdr_fusion = (try? c.decodeIfPresent(Float.self, forKey: .hdr_fusion)) ?? 0
        temperature = (try? c.decodeIfPresent(Float.self, forKey: .temperature)) ?? 0
        tint = (try? c.decodeIfPresent(Float.self, forKey: .tint)) ?? 0
        saturation = (try? c.decodeIfPresent(Float.self, forKey: .saturation)) ?? 0
        vibrance = (try? c.decodeIfPresent(Float.self, forKey: .vibrance)) ?? 0
        structure = (try? c.decodeIfPresent(Float.self, forKey: .structure)) ?? 0
        sharpen = (try? c.decodeIfPresent(Float.self, forKey: .sharpen)) ?? 0
        dehaze = (try? c.decodeIfPresent(Float.self, forKey: .dehaze)) ?? 0
        golden_hour = (try? c.decodeIfPresent(Float.self, forKey: .golden_hour)) ?? 0
        accent = (try? c.decodeIfPresent(Float.self, forKey: .accent)) ?? 0
        relight_near = (try? c.decodeIfPresent(Float.self, forKey: .relight_near)) ?? 0
        relight_far = (try? c.decodeIfPresent(Float.self, forKey: .relight_far)) ?? 0
        vignette = (try? c.decodeIfPresent(Float.self, forKey: .vignette)) ?? 0
        sc_midtones = (try? c.decodeIfPresent(Float.self, forKey: .sc_midtones)) ?? 0
        portrait_blemishes = (try? c.decodeIfPresent(Bool.self, forKey: .portrait_blemishes)) ?? false
        portrait_skin_smooth = (try? c.decodeIfPresent(Float.self, forKey: .portrait_skin_smooth)) ?? 0
        portrait_eye_enhance = (try? c.decodeIfPresent(Float.self, forKey: .portrait_eye_enhance)) ?? 0
        portrait_undereye = (try? c.decodeIfPresent(Float.self, forKey: .portrait_undereye)) ?? 0
        portrait_face_light = (try? c.decodeIfPresent(Float.self, forKey: .portrait_face_light)) ?? 0
    }
}

struct VLMRetouchLayer: Codable, Equatable, Sendable {
    var target: String
    var reason: String
    var exposure: Float = 0
    var highlights: Float = 0
    var shadows: Float = 0
    var whites: Float = 0
    var blacks: Float = 0
    var contrast: Float = 0
    var temperature: Float = 0
    var saturation: Float = 0
    var vibrance: Float = 0
    var structure: Float = 0
    var dehaze: Float = 0
    var opacity: Float = 100
    var x: Float?
    var y: Float?

    init(
        target: String, reason: String = "", exposure: Float = 0, highlights: Float = 0,
        shadows: Float = 0, whites: Float = 0, blacks: Float = 0, contrast: Float = 0,
        temperature: Float = 0, saturation: Float = 0, vibrance: Float = 0,
        structure: Float = 0, dehaze: Float = 0, opacity: Float = 100,
        x: Float? = nil, y: Float? = nil
    ) {
        self.target = target; self.reason = reason; self.exposure = exposure
        self.highlights = highlights; self.shadows = shadows; self.whites = whites
        self.blacks = blacks; self.contrast = contrast; self.temperature = temperature
        self.saturation = saturation; self.vibrance = vibrance; self.structure = structure
        self.dehaze = dehaze; self.opacity = opacity; self.x = x; self.y = y
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        target = (try? c.decodeIfPresent(String.self, forKey: .target)) ?? "highlights"
        reason = (try? c.decodeIfPresent(String.self, forKey: .reason)) ?? ""
        exposure = (try? c.decodeIfPresent(Float.self, forKey: .exposure)) ?? 0
        highlights = (try? c.decodeIfPresent(Float.self, forKey: .highlights)) ?? 0
        shadows = (try? c.decodeIfPresent(Float.self, forKey: .shadows)) ?? 0
        whites = (try? c.decodeIfPresent(Float.self, forKey: .whites)) ?? 0
        blacks = (try? c.decodeIfPresent(Float.self, forKey: .blacks)) ?? 0
        contrast = (try? c.decodeIfPresent(Float.self, forKey: .contrast)) ?? 0
        temperature = (try? c.decodeIfPresent(Float.self, forKey: .temperature)) ?? 0
        saturation = (try? c.decodeIfPresent(Float.self, forKey: .saturation)) ?? 0
        vibrance = (try? c.decodeIfPresent(Float.self, forKey: .vibrance)) ?? 0
        structure = (try? c.decodeIfPresent(Float.self, forKey: .structure)) ?? 0
        dehaze = (try? c.decodeIfPresent(Float.self, forKey: .dehaze)) ?? 0
        opacity = (try? c.decodeIfPresent(Float.self, forKey: .opacity)) ?? 100
        x = try? c.decodeIfPresent(Float.self, forKey: .x)
        y = try? c.decodeIfPresent(Float.self, forKey: .y)
    }
}

struct VLMRetouchPlan: Codable, Equatable, Sendable {
    var scene: String
    var diagnosis: String
    var plan: String
    var base_model: String
    var base_amount: Float
    var adjustments: VLMRetouchAdjustments
    var layers: [VLMRetouchLayer]?
    var inference_ms: Double?
    var critique_notes: [String]?

    var baseModelStyle: RSFNetStyle? {
        switch base_model.lowercased() {
        case "rsfnet_ppr10k_a": return .ppr10kA
        case "rsfnet_ppr10k_b": return .ppr10kB
        case "rsfnet_ppr10k_c": return .ppr10kC
        case "rsfnet_fivek": return .fivek
        case "seplut_ppr10k_a": return .seplutPPR10kA
        case "seplut_fivek": return .seplutFivek
        case "adaint_ppr10k_a": return .adaintPPR10kA
        case "adaint_fivek": return .adaintFivek
        default: return nil
        }
    }

    var baseModelBadge: String {
        if let st = baseModelStyle {
            return "\(st.shortLabel) · \(Int(base_amount.rounded()))%"
        }
        return "White-Box"
    }

    static func parse(from rawText: String) -> VLMRetouchPlan? {
        var cleaned = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let startRange = cleaned.range(of: "{"),
           let endRange = cleaned.range(of: "}", options: .backwards),
           startRange.lowerBound <= endRange.lowerBound {
            cleaned = String(cleaned[startRange.lowerBound...endRange.lowerBound])
        }
        guard let data = cleaned.data(using: .utf8),
              var decoded = try? JSONDecoder().decode(VLMRetouchPlan.self, from: data) else {
            return nil
        }
        decoded.base_amount = min(max(decoded.base_amount, 0), 100)
        decoded.adjustments.exposure = min(max(decoded.adjustments.exposure, -1.5), 1.5)
        decoded.adjustments.contrast = min(max(decoded.adjustments.contrast, -40), 50)
        decoded.adjustments.highlights = min(max(decoded.adjustments.highlights, -80), 40)
        decoded.adjustments.shadows = min(max(decoded.adjustments.shadows, -30), 70)
        decoded.adjustments.whites = min(max(decoded.adjustments.whites, -50), 40)
        decoded.adjustments.blacks = min(max(decoded.adjustments.blacks, -40), 40)
        decoded.adjustments.hdr_fusion = min(max(decoded.adjustments.hdr_fusion, 0), 70)
        decoded.adjustments.temperature = min(max(decoded.adjustments.temperature, -50), 50)
        decoded.adjustments.tint = min(max(decoded.adjustments.tint, -30), 30)
        decoded.adjustments.saturation = min(max(decoded.adjustments.saturation, -40), 35)
        decoded.adjustments.vibrance = min(max(decoded.adjustments.vibrance, -20), 45)
        decoded.adjustments.structure = min(max(decoded.adjustments.structure, -20), 40)
        decoded.adjustments.sharpen = min(max(decoded.adjustments.sharpen, 0), 40)
        decoded.adjustments.dehaze = min(max(decoded.adjustments.dehaze, 0), 40)
        decoded.adjustments.golden_hour = min(max(decoded.adjustments.golden_hour, 0), 45)
        decoded.adjustments.accent = min(max(decoded.adjustments.accent, 0), 45)
        decoded.adjustments.relight_near = min(max(decoded.adjustments.relight_near, -40), 50)
        decoded.adjustments.relight_far = min(max(decoded.adjustments.relight_far, -40), 30)
        decoded.adjustments.vignette = min(max(decoded.adjustments.vignette, -45), 0)
        decoded.adjustments.sc_midtones = min(max(decoded.adjustments.sc_midtones, 0), 35)
        decoded.adjustments.portrait_skin_smooth = min(max(decoded.adjustments.portrait_skin_smooth, 0), 55)
        decoded.adjustments.portrait_eye_enhance = min(max(decoded.adjustments.portrait_eye_enhance, 0), 60)
        decoded.adjustments.portrait_undereye = min(max(decoded.adjustments.portrait_undereye, 0), 55)
        decoded.adjustments.portrait_face_light = min(max(decoded.adjustments.portrait_face_light, 0), 50)
        if let rawLayers = decoded.layers {
            decoded.layers = Array(rawLayers.prefix(4)).map { layer in
                var l = layer
                l.exposure = min(max(l.exposure, -1.8), 1.5)
                l.highlights = min(max(l.highlights, -85), 40)
                l.shadows = min(max(l.shadows, -30), 75)
                l.whites = min(max(l.whites, -50), 35)
                l.blacks = min(max(l.blacks, -40), 35)
                l.contrast = min(max(l.contrast, -30), 45)
                l.temperature = min(max(l.temperature, -40), 40)
                l.saturation = min(max(l.saturation, -35), 30)
                l.vibrance = min(max(l.vibrance, -20), 40)
                l.structure = min(max(l.structure, -20), 35)
                l.dehaze = min(max(l.dehaze, 0), 35)
                l.opacity = min(max(l.opacity, 30), 100)
                if let lx = l.x { l.x = min(max(lx, 0), 1) }
                if let ly = l.y { l.y = min(max(ly, 0), 1) }
                return l
            }
        }
        return decoded
    }
}

struct VLMZoneSummary: Encodable, Sendable {
    let area_pct: Float
    let p50: Float
    let p95: Float
    let clip_pct: Float

    init(_ s: pc_zone_stats_t) {
        area_pct = (s.area_frac * 1000).rounded() / 10
        p50 = (s.p50 * 100).rounded() / 100
        p95 = (s.p95 * 100).rounded() / 100
        clip_pct = (s.hi_clip_pct * 10).rounded() / 10
    }
}

struct VLMZonesTelemetry: Encodable, Sendable {
    let sky: VLMZoneSummary
    let subject: VLMZoneSummary
    let background: VLMZoneSummary
    let highlights: VLMZoneSummary
    let shadows: VLMZoneSummary

    init(_ report: pc_auto_layers_report_t) {
        sky = VLMZoneSummary(report.sky)
        subject = VLMZoneSummary(report.subject)
        background = VLMZoneSummary(report.background)
        highlights = VLMZoneSummary(report.highlights)
        shadows = VLMZoneSummary(report.shadows)
    }
}

struct VLMPhotoTelemetry: Encodable, Sendable {
    let mean_luma: Float
    let dynamic_range: Float
    let warmth: Float
    let saturation: Float
    let shadow_clip_pct: Float
    let highlight_clip_pct: Float
    let is_portrait: Bool
    let blemish_count: Int
    let eye_dimness: Float
    let undereye_darkness: Float
    let skin_unevenness: Float
    let face_underexposure: Float
    let iso: Int
    let aperture: Double
    let focal_mm: Double
    let is_raw: Bool
    var zones: VLMZonesTelemetry? = nil
}

enum VLMRetouchApplier {
    static func buildAndCritiqueParams(
        plan: VLMRetouchPlan,
        baseParams: pc_edit_params_t,
        workingImage: ManagedImage?,
        presetImage: ManagedImage?,
        portraitReport: PortraitReport?
    ) -> (params: pc_edit_params_t, critiqueNotes: [String]) {
        var p = pc_edit_params_t.makeDefault()
        // Preserve geometry from baseParams
        p.crop_x = baseParams.crop_x
        p.crop_y = baseParams.crop_y
        p.crop_w = baseParams.crop_w
        p.crop_h = baseParams.crop_h
        p.straighten = baseParams.straighten
        p.rotate_steps = baseParams.rotate_steps
        p.flip_h = baseParams.flip_h
        p.flip_v = baseParams.flip_v

        let adj = plan.adjustments
        var usedNeuralBase = false

        if let style = plan.baseModelStyle,
           let src = presetImage ?? workingImage,
           let fitted = AIEngine.estimateRetouchSliders(image: src, style: style.rawValue) {
            usedNeuralBase = true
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
                fitted.exposure, fitted.contrast, fitted.highlights, fitted.shadows,
                fitted.whites, fitted.blacks, fitted.temperature, fitted.tint,
                fitted.saturation, fitted.vibrance
            )
            p.ai_sliders_applied = 1
            p.rsfnet_style = style.rawValue
            p.rsfnet_amount = max(20, plan.base_amount)
            p.enabled_tools |= UInt32(PC_TOOL_AI_RETOUCH)
        }

        // Apply VLM adjustments (subtle deltas when neural base is active, full sliders when white-box)
        let deltaScale: Float = usedNeuralBase ? 0.55 : 1.0
        p.exposure = min(max(p.exposure + adj.exposure * deltaScale, -2.0), 2.0)
        p.contrast = min(max(p.contrast + adj.contrast * deltaScale, -60), 70)
        p.highlights = min(max(p.highlights + adj.highlights * (usedNeuralBase ? 0.65 : 1.0), -100), 60)
        p.shadows = min(max(p.shadows + adj.shadows * deltaScale, -60), 90)
        p.whites = min(max(p.whites + adj.whites * (usedNeuralBase ? 0.65 : 1.0), -80), 60)
        p.blacks = min(max(p.blacks + adj.blacks * deltaScale, -60), 60)
        p.temperature = min(max(p.temperature + adj.temperature * deltaScale, -70), 70)
        p.tint = min(max(p.tint + adj.tint * deltaScale, -50), 50)
        p.saturation = min(max(p.saturation + adj.saturation * deltaScale, -60), 50)
        p.vibrance = min(max(p.vibrance + adj.vibrance * deltaScale, -40), 60)

        if abs(p.exposure) > 0.01 || abs(p.contrast) > 0.01 || abs(p.highlights) > 0.01 ||
            abs(p.shadows) > 0.01 || abs(p.whites) > 0.01 || abs(p.blacks) > 0.01 ||
            abs(p.temperature) > 0.01 || abs(p.tint) > 0.01 || adj.hdr_fusion > 0.5 {
            p.hdr_fusion = adj.hdr_fusion
            p.enabled_tools |= UInt32(PC_TOOL_DEVELOP)
        }
        if abs(p.saturation) > 0.01 || abs(p.vibrance) > 0.01 {
            p.enabled_tools |= UInt32(PC_TOOL_COLOR)
        }

        if abs(adj.structure) > 0.5 {
            p.structure_amount = adj.structure
            p.enabled_tools |= UInt32(PC_TOOL_STRUCTURE)
        }
        if adj.sharpen > 0.5 {
            p.sharpen_amount = adj.sharpen
            p.sharpen_masking = 35
            p.enabled_tools |= UInt32(PC_TOOL_DETAILS)
        }
        if adj.dehaze > 0.5 || adj.golden_hour > 0.5 {
            p.dehaze = adj.dehaze
            p.golden_hour = adj.golden_hour
            p.enabled_tools |= UInt32(PC_TOOL_LANDSCAPE)
        }
        if adj.accent > 0.5 {
            p.accent = adj.accent
            p.enabled_tools |= UInt32(PC_TOOL_ENHANCE)
        }
        if abs(adj.relight_near) > 0.5 || abs(adj.relight_far) > 0.5 {
            p.relight_near = adj.relight_near
            p.relight_far = adj.relight_far
            p.enabled_tools |= UInt32(PC_TOOL_RELIGHT)
        }
        if adj.vignette < -0.5 {
            p.vignette_amount = adj.vignette
            p.enabled_tools |= UInt32(PC_TOOL_VIGNETTE)
        }
        if adj.sc_midtones > 0.5 {
            p.sc_midtones = adj.sc_midtones
            p.enabled_tools |= UInt32(PC_TOOL_SUPERCONTRAST)
        }

        if let report = portraitReport {
            let wantPortrait = adj.portrait_blemishes ||
                adj.portrait_skin_smooth > 0.5 ||
                adj.portrait_eye_enhance > 0.5 ||
                adj.portrait_undereye > 0.5 ||
                adj.portrait_face_light > 0.5
            if wantPortrait {
                p.portrait_face = report.face
                p.enabled_tools |= UInt32(PC_TOOL_PORTRAIT)
                if adj.portrait_blemishes && !report.blemishSpots.isEmpty {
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
                p.portrait_skin_smooth = adj.portrait_skin_smooth
                p.portrait_eye_enhance = adj.portrait_eye_enhance
                p.portrait_undereye = adj.portrait_undereye
                p.portrait_face_light = adj.portrait_face_light
            }
        }

        // Compile VLM-requested local layers into editable pc_mask_layer_t slots
        if let vlmLayers = plan.layers, !vlmLayers.isEmpty {
            let needsSubject = vlmLayers.contains {
                let t = $0.target.lowercased()
                return t == "subject" || t == "background"
            }
            var subjectID: UInt32 = 0
            if needsSubject {
                subjectID = UInt32.random(in: 1...UInt32.max)
                if let src = workingImage {
                    let alpha = SubjectMask.detect(in: src)
                    SubjectMask.store(alpha, for: subjectID)
                } else {
                    SubjectMask.store(nil, for: subjectID)
                }
            }

            for layer in vlmLayers.prefix(4) {
                guard Int(p.mask_count) < Int(PC_MAX_MASKS) else { break }
                var m = pc_mask_layer_t()
                m.id = UInt32.random(in: 1...UInt32.max)
                m.enabled = 1
                m.combine_op = Int32(PC_MASK_OP_ADD)
                m.opacity = layer.opacity
                m.feather = 45
                m.range_min = 0
                m.range_max = 1
                m.range_hue = 210
                m.range_hue_width = 35
                m.is_auto = 1
                m.luma_use_base = 1

                let target = layer.target.lowercased()
                let defaultLabel: String
                switch target {
                case "sky":
                    m.type = Int32(PC_MASK_AI_SKY)
                    defaultLabel = "VLM: Sky"
                case "subject":
                    m.type = Int32(PC_MASK_AI_SUBJECT)
                    m.id = subjectID != 0 ? subjectID : m.id
                    m.feather = 35
                    defaultLabel = "VLM: Subject"
                case "background":
                    m.type = Int32(PC_MASK_AI_SUBJECT)
                    m.id = subjectID != 0 ? subjectID : m.id
                    m.inverted = 1
                    m.feather = 45
                    defaultLabel = "VLM: Background"
                case "foreground":
                    m.type = Int32(PC_MASK_AI_DEPTH)
                    m.range_min = 0.52
                    m.range_max = 1.0
                    defaultLabel = "VLM: Foreground"
                case "highlights":
                    m.type = Int32(PC_MASK_LUMA_RANGE)
                    m.range_min = 0.74
                    m.range_max = 1.0
                    m.feather = 55
                    defaultLabel = "VLM: Highlights"
                case "shadows":
                    m.type = Int32(PC_MASK_LUMA_RANGE)
                    m.range_min = 0.0
                    m.range_max = 0.36
                    m.feather = 60
                    defaultLabel = "VLM: Shadows"
                case "radial_light":
                    m.type = Int32(PC_MASK_RADIAL)
                    m.x0 = layer.x ?? 0.5
                    m.y0 = layer.y ?? 0.4
                    m.rx = 0.42
                    m.ry = 0.42
                    m.feather = 80
                    defaultLabel = "VLM: Light"
                default:
                    continue
                }
                let label = layer.reason.isEmpty ? defaultLabel : "VLM: \(layer.reason)"
                writeCString(String(label.prefix(31)), to: &m.name)
                m.exposure = layer.exposure
                m.highlights = layer.highlights
                m.shadows = layer.shadows
                m.whites = layer.whites
                m.blacks = layer.blacks
                m.contrast = layer.contrast
                m.temperature = layer.temperature
                m.saturation = layer.saturation
                m.vibrance = layer.vibrance
                m.structure = layer.structure
                m.dehaze = layer.dehaze
                _ = p.addMaskLayer(m)
            }
        }

        // Faces and light spots were found on the whole photo
        if let src = workingImage { p.followGeometry(from: nil, photoSize: src.size) }

        // C11 Self-Critique Pass: guard against highlight blowout & crushed shadows
        var notes: [String] = []
        if let src = workingImage {
            let evalImg = src.resized(maxDim: 512) ?? src
            if let origHist = evalImg.process(params: .makeDefault(), applyCrop: false)?.computeHistogram(),
               let testHist = evalImg.process(params: p, applyCrop: false)?.computeHistogram() {
                if testHist.highlightClipPct > 3.5 && origHist.highlightClipPct < 2.5 {
                    p.highlights = max(-100, p.highlights - 18)
                    p.exposure = max(-2.0, p.exposure - 0.12)
                    p.enabled_tools |= UInt32(PC_TOOL_DEVELOP)
                    var tightenedLayer = false
                    for i in 0..<Int(p.mask_count) {
                        var m = p.maskLayer(at: i)
                        if m.type == Int32(PC_MASK_AI_SKY) || (m.type == Int32(PC_MASK_LUMA_RANGE) && m.range_min > 0.6) {
                            m.highlights = max(-100, m.highlights - 20)
                            m.exposure = max(-3, m.exposure - 0.25)
                            p.setMaskLayer(m, at: i)
                            tightenedLayer = true
                        }
                    }
                    if !tightenedLayer && Int(p.mask_count) < Int(PC_MAX_MASKS) {
                        var guardMask = pc_mask_layer_t()
                        guardMask.id = UInt32.random(in: 1...UInt32.max)
                        guardMask.enabled = 1
                        guardMask.type = Int32(PC_MASK_LUMA_RANGE)
                        guardMask.combine_op = Int32(PC_MASK_OP_ADD)
                        guardMask.opacity = 100
                        guardMask.feather = 55
                        guardMask.range_min = 0.78
                        guardMask.range_max = 1.0
                        guardMask.is_auto = 1
                        guardMask.luma_use_base = 1
                        guardMask.highlights = -45
                        guardMask.exposure = -0.35
                        writeCString("Auto: HiGuard", to: &guardMask.name)
                        _ = p.addMaskLayer(guardMask)
                    }
                    notes.append("Protected highlights")
                }
                if testHist.shadowClipPct > 6.5 && origHist.shadowClipPct < 4.5 {
                    p.blacks = min(60, p.blacks + 12)
                    p.shadows = min(90, p.shadows + 12)
                    p.enabled_tools |= UInt32(PC_TOOL_DEVELOP)
                    notes.append("Lifted shadows")
                }
            }
        }

        return (p, notes)
    }
}

final class VLMRetouchWorker: @unchecked Sendable {
    static let shared = VLMRetouchWorker()

    static let modelFilename = "Qwen3.5-4B-Q4_K_M.gguf"
    static let mmprojFilename = "mmproj-F16.gguf"
    static let baseDownloadURL = "https://huggingface.co/unsloth/Qwen3.5-4B-GGUF/resolve/main"

    private let queue = DispatchQueue(label: "com.photocat.vlm.native")
    private let idleUnloadSeconds: TimeInterval = 300
    private var idleWorkItem: DispatchWorkItem?
    private var activeDownloadTask: Task<Void, Error>?

    enum WorkerError: LocalizedError {
        case modelDownloadFailed(String)
        case initFailed(String)
        case analyzeFailed(String)
        case badResponse(String)

        var errorDescription: String? {
            switch self {
            case .modelDownloadFailed(let m): return "VLM download failed: \(m)"
            case .initFailed(let m): return "VLM load failed: \(m)"
            case .analyzeFailed(let m): return "VLM error: \(m)"
            case .badResponse(let m): return "Invalid VLM JSON: \(m)"
            }
        }
    }

    var isInstalled: Bool { true }

    static var modelsDirectoryURL: URL {
        let fm = FileManager.default
        if let bundleRes = Bundle.main.resourceURL?.appendingPathComponent("Models/vlm") {
            let m = bundleRes.appendingPathComponent(modelFilename)
            let p = bundleRes.appendingPathComponent(mmprojFilename)
            if fm.isReadableFile(atPath: m.path) && fm.isReadableFile(atPath: p.path) {
                return bundleRes
            }
        }
        return fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/PhotoCat/vlm_models")
    }

    static var modelURL: URL { modelsDirectoryURL.appendingPathComponent(modelFilename) }
    static var mmprojURL: URL { modelsDirectoryURL.appendingPathComponent(mmprojFilename) }

    static var areModelsPresent: Bool {
        let fm = FileManager.default
        return fm.isReadableFile(atPath: modelURL.path) && fm.isReadableFile(atPath: mmprojURL.path)
    }

    private static let logURL: URL = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/PhotoCat/vlm.log")
    }()

    private static func appendLog(_ message: String) {
        let fm = FileManager.default
        let dir = logURL.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let ts = ISO8601DateFormatter().string(from: Date())
        let line = "[\(ts)] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        if fm.fileExists(atPath: logURL.path),
           let fh = try? FileHandle(forWritingTo: logURL) {
            fh.seekToEndOfFile()
            fh.write(data)
            try? fh.close()
        } else {
            try? data.write(to: logURL)
        }
    }

    private final class StatusBox: @unchecked Sendable {
        let callback: @Sendable (String) -> Void
        init(_ callback: @escaping @Sendable (String) -> Void) { self.callback = callback }
    }

    private final class ProgressDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let label: String
        let destination: URL
        let onProgress: @Sendable (String) -> Void
        var continuation: CheckedContinuation<Void, Error>?
        private var lastPercent: Int = -1
        private var finished = false
        private let lock = NSLock()

        init(label: String, destination: URL, onProgress: @escaping @Sendable (String) -> Void) {
            self.label = label
            self.destination = destination
            self.onProgress = onProgress
        }

        private func finish(_ result: Result<Void, Error>) {
            lock.lock()
            guard !finished, let cont = continuation else {
                lock.unlock()
                return
            }
            finished = true
            continuation = nil
            lock.unlock()
            cont.resume(with: result)
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didWriteData bytesWritten: Int64,
            totalBytesWritten: Int64,
            totalBytesExpectedToWrite: Int64
        ) {
            guard totalBytesExpectedToWrite > 0 else { return }
            let pct = Int((Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)) * 100.0)
            if pct != lastPercent {
                lastPercent = pct
                onProgress("Downloading \(label) (\(pct)%)...")
            }
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didFinishDownloadingTo location: URL
        ) {
            let fm = FileManager.default
            if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                finish(.failure(WorkerError.modelDownloadFailed("HTTP \(http.statusCode) for \(label)")))
                return
            }
            let partURL = destination.appendingPathExtension("part")
            do {
                try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: partURL.path) { try fm.removeItem(at: partURL) }
                try fm.moveItem(at: location, to: partURL)
                if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
                try fm.moveItem(at: partURL, to: destination)
                finish(.success(()))
            } catch {
                finish(.failure(WorkerError.modelDownloadFailed(error.localizedDescription)))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error {
                finish(.failure(WorkerError.modelDownloadFailed(error.localizedDescription)))
            }
        }
    }

    private func downloadFile(
        url: URL,
        destination: URL,
        label: String,
        onStatus: @escaping @Sendable (String) -> Void
    ) async throws {
        Self.appendLog("Downloading \(label) from \(url.absoluteString)")
        onStatus("Downloading \(label) (0%)...")
        let delegate = ProgressDownloadDelegate(label: label, destination: destination, onProgress: onStatus)
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            delegate.continuation = cont
            let task = session.downloadTask(with: url)
            task.resume()
        }
        Self.appendLog("Finished downloading \(label) -> \(destination.path)")
    }

    func ensureModelsDownloaded(onStatus: @escaping @Sendable (String) -> Void) async throws {
        let fm = FileManager.default
        let dir = Self.modelsDirectoryURL
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        if !fm.isReadableFile(atPath: Self.mmprojURL.path) {
            let url = URL(string: "\(Self.baseDownloadURL)/\(Self.mmprojFilename)")!
            try await downloadFile(url: url, destination: Self.mmprojURL, label: "vision encoder", onStatus: onStatus)
        }
        if !fm.isReadableFile(atPath: Self.modelURL.path) {
            let url = URL(string: "\(Self.baseDownloadURL)/\(Self.modelFilename)")!
            try await downloadFile(url: url, destination: Self.modelURL, label: "Qwen3.5-4B", onStatus: onStatus)
        }
    }

    private func resetIdleTimerLocked() {
        idleWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard self != nil else { return }
            Self.appendLog("Unloading Qwen3.5-4B after idle timeout")
            pc_vlm_shutdown()
        }
        idleWorkItem = work
        queue.asyncAfter(deadline: .now() + idleUnloadSeconds, execute: work)
    }

    func analyze(
        image: ManagedImage,
        userPrompt: String,
        telemetry: VLMPhotoTelemetry,
        onStatus: @escaping @Sendable (String) -> Void
    ) async throws -> VLMRetouchPlan {
        try await ensureModelsDownloaded(onStatus: onStatus)

        let telData = (try? JSONEncoder().encode(telemetry)) ?? Data("{}".utf8)
        let telemetryJSON = String(data: telData, encoding: .utf8) ?? "{}"
        let modelPath = Self.modelURL.path
        let mmprojPath = Self.mmprojURL.path

        return try await withCheckedThrowingContinuation { cont in
            queue.async { [weak self] in
                guard let self else {
                    cont.resume(throwing: WorkerError.analyzeFailed("Worker released"))
                    return
                }
                self.idleWorkItem?.cancel()
                self.idleWorkItem = nil

                var errBuf = [CChar](repeating: 0, count: 1024)
                if pc_vlm_is_loaded() == 0 {
                    onStatus("Loading Qwen3.5-4B (Metal)...")
                    Self.appendLog("Loading native C VLM: model=\(modelPath) mmproj=\(mmprojPath)")
                    let initStatus = modelPath.withCString { mp in
                        mmprojPath.withCString { pp in
                            pc_vlm_init(mp, pp, &errBuf, errBuf.count)
                        }
                    }
                    if initStatus != PC_OK {
                        let msg = String(cString: errBuf)
                        Self.appendLog("pc_vlm_init failed (\(initStatus)): \(msg)")
                        cont.resume(throwing: WorkerError.initFailed(msg.isEmpty ? "status \(initStatus)" : msg))
                        return
                    }
                }

                var outBuf = [CChar](repeating: 0, count: 65536)
                var inferMs: Double = 0
                let statusBox = StatusBox(onStatus)
                let unmanagedBox = Unmanaged.passUnretained(statusBox).toOpaque()

                let st = withExtendedLifetime(image) {
                    userPrompt.withCString { promptPtr in
                        telemetryJSON.withCString { telPtr in
                            pc_vlm_analyze(
                                image.ptr,
                                promptPtr,
                                telPtr,
                                &outBuf,
                                outBuf.count,
                                &inferMs,
                                { msgPtr, userData in
                                    guard let msgPtr, let userData else { return }
                                    let box = Unmanaged<StatusBox>.fromOpaque(userData).takeUnretainedValue()
                                    box.callback(String(cString: msgPtr))
                                },
                                unmanagedBox,
                                &errBuf,
                                errBuf.count
                            )
                        }
                    }
                }

                self.resetIdleTimerLocked()

                if st != PC_OK {
                    let msg = String(cString: errBuf)
                    Self.appendLog("pc_vlm_analyze failed (\(st)): \(msg)")
                    cont.resume(throwing: WorkerError.analyzeFailed(msg.isEmpty ? "status \(st)" : msg))
                    return
                }

                let rawOut = String(cString: outBuf)
                guard var plan = VLMRetouchPlan.parse(from: rawOut) else {
                    Self.appendLog("Failed to parse VLM JSON (\(Int(inferMs)) ms): \(rawOut.prefix(300))")
                    cont.resume(throwing: WorkerError.badResponse(String(rawOut.prefix(120))))
                    return
                }
                plan.inference_ms = inferMs
                Self.appendLog("Analyze ok (\(Int(inferMs)) ms): scene=\(plan.scene) base=\(plan.base_model)")
                cont.resume(returning: plan)
            }
        }
    }

    func shutdown() {
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        queue.sync {
            idleWorkItem?.cancel()
            idleWorkItem = nil
            pc_vlm_shutdown()
        }
    }
}
