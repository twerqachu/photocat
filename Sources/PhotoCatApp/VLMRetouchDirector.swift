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
        portrait_eye_enhance: Float = 0, portrait_undereye: Float = 0, portrait_face_light: Float = 0
    ) {
        self.exposure = exposure; self.contrast = contrast; self.highlights = highlights
        self.shadows = shadows; self.whites = whites; self.blacks = blacks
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

struct VLMRetouchPlan: Codable, Equatable, Sendable {
    var scene: String
    var diagnosis: String
    var plan: String
    var base_model: String
    var base_amount: Float
    var adjustments: VLMRetouchAdjustments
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
        return decoded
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
            abs(p.temperature) > 0.01 || abs(p.tint) > 0.01 {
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

    private let marker = "PHOTOCAT_JSON:"
    private let queue = DispatchQueue(label: "com.photocat.vlm.worker")
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutBuffer = Data()
    private var pendingCallbacks: [Int: (Result<VLMRetouchPlan, Error>) -> Void] = [:]
    private var nextID: Int = 1
    private var isReady: Bool = false
    private var statusHandler: ((String) -> Void)?

    enum WorkerError: LocalizedError {
        case notInstalled
        case startFailed(String)
        case remoteError(String)
        case timeout
        case badResponse

        var errorDescription: String? {
            switch self {
            case .notInstalled: return "Local VLM runtime (.vlm_venv) not found"
            case .startFailed(let m): return "VLM start failed: \(m)"
            case .remoteError(let m): return m
            case .timeout: return "VLM timed out"
            case .badResponse: return "Invalid VLM JSON response"
            }
        }
    }

    private func locatePaths() -> (python: String, script: String)? {
        let fm = FileManager.default
        let cwd = fm.currentDirectoryPath
        let bundleRes = Bundle.main.resourceURL?.path
        let appParent = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().path

        let pythonCandidates = [
            "\(cwd)/.vlm_venv/bin/python",
            "\(appParent)/.vlm_venv/bin/python",
            "/Users/dp/Documents/photocat/.vlm_venv/bin/python"
        ]
        var scriptCandidates = [
            "\(cwd)/scripts/vlm_retouch_worker.py",
            "\(appParent)/scripts/vlm_retouch_worker.py",
            "/Users/dp/Documents/photocat/scripts/vlm_retouch_worker.py"
        ]
        if let bundleRes {
            scriptCandidates.insert("\(bundleRes)/vlm_retouch_worker.py", at: 0)
        }

        guard let py = pythonCandidates.first(where: { fm.isExecutableFile(atPath: $0) }),
              let sc = scriptCandidates.first(where: { fm.fileExists(atPath: $0) }) else {
            return nil
        }
        return (py, sc)
    }

    var isInstalled: Bool { locatePaths() != nil }

    func analyze(
        imagePath: String,
        userPrompt: String,
        telemetry: VLMPhotoTelemetry,
        onStatus: @escaping @Sendable (String) -> Void
    ) async throws -> VLMRetouchPlan {
        guard let paths = locatePaths() else {
            throw WorkerError.notInstalled
        }

        return try await withCheckedThrowingContinuation { cont in
            queue.async { [weak self] in
                guard let self else {
                    cont.resume(throwing: WorkerError.startFailed("Worker released"))
                    return
                }
                self.statusHandler = onStatus
                do {
                    try self.ensureStarted(pythonPath: paths.python, scriptPath: paths.script)
                } catch {
                    cont.resume(throwing: error)
                    return
                }

                let reqID = self.nextID
                self.nextID += 1

                var finished = false
                let finish: (Result<VLMRetouchPlan, Error>) -> Void = { result in
                    guard !finished else { return }
                    finished = true
                    cont.resume(with: result)
                }
                self.pendingCallbacks[reqID] = finish

                let timeoutSec: Double = self.isReady ? 35.0 : 120.0
                self.queue.asyncAfter(deadline: .now() + timeoutSec) { [weak self] in
                    guard let self, let cb = self.pendingCallbacks.removeValue(forKey: reqID) else { return }
                    cb(.failure(WorkerError.timeout))
                }

                let telData = (try? JSONEncoder().encode(telemetry)) ?? Data("{}".utf8)
                let telObj = (try? JSONSerialization.jsonObject(with: telData)) ?? [:]
                let payload: [String: Any] = [
                    "id": reqID,
                    "image_path": imagePath,
                    "user_prompt": userPrompt,
                    "telemetry": telObj
                ]
                guard var lineData = try? JSONSerialization.data(withJSONObject: payload) else {
                    self.pendingCallbacks.removeValue(forKey: reqID)
                    finish(.failure(WorkerError.badResponse))
                    return
                }
                lineData.append(0x0A)

                if self.isReady {
                    onStatus("Analyzing photo with Qwen2.5-VL-3B...")
                } else {
                    onStatus("Loading Qwen2.5-VL-3B (first run)...")
                }

                do {
                    try self.stdinHandle?.write(contentsOf: lineData)
                } catch {
                    self.pendingCallbacks.removeValue(forKey: reqID)
                    finish(.failure(WorkerError.startFailed(error.localizedDescription)))
                }
            }
        }
    }

    private func ensureStarted(pythonPath: String, scriptPath: String) throws {
        if let proc = process, proc.isRunning {
            return
        }
        isReady = false
        stdoutBuffer.removeAll()

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: pythonPath)
        proc.arguments = [scriptPath]
        var env = ProcessInfo.processInfo.environment
        env["HF_HUB_DISABLE_PROGRESS_BARS"] = "1"
        env["TOKENIZERS_PARALLELISM"] = "false"
        proc.environment = env

        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] fh in
            let data = fh.availableData
            guard !data.isEmpty else { return }
            self?.queue.async { [weak self] in
                self?.consumeStdout(data)
            }
        }
        errPipe.fileHandleForReading.readabilityHandler = { _ in
            _ = errPipe.fileHandleForReading.availableData
        }

        proc.terminationHandler = { [weak self] _ in
            self?.queue.async { [weak self] in
                guard let self else { return }
                self.isReady = false
                let pending = self.pendingCallbacks
                self.pendingCallbacks.removeAll()
                for cb in pending.values {
                    cb(.failure(WorkerError.remoteError("VLM process exited")))
                }
            }
        }

        do {
            try proc.run()
        } catch {
            throw WorkerError.startFailed(error.localizedDescription)
        }
        self.process = proc
        self.stdinHandle = inPipe.fileHandleForWriting
    }

    private func consumeStdout(_ data: Data) {
        stdoutBuffer.append(data)
        while let nlIndex = stdoutBuffer.firstIndex(of: 0x0A) {
            let lineData = stdoutBuffer[..<nlIndex]
            stdoutBuffer.removeSubrange(...nlIndex)
            guard let line = String(data: lineData, encoding: .utf8) else { continue }
            guard line.hasPrefix(marker) else { continue }
            let jsonStr = String(line.dropFirst(marker.count))
            guard let jData = jsonStr.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: jData) as? [String: Any] else {
                continue
            }

            if let event = obj["event"] as? String {
                if event == "ready" {
                    isReady = true
                    statusHandler?("Analyzing photo with Qwen2.5-VL-3B...")
                } else if event == "status", let msg = obj["message"] as? String {
                    statusHandler?(msg)
                } else if event == "error", let msg = obj["message"] as? String {
                    let pending = pendingCallbacks
                    pendingCallbacks.removeAll()
                    for cb in pending.values {
                        cb(.failure(WorkerError.remoteError(msg)))
                    }
                }
                continue
            }

            if let reqID = obj["id"] as? Int,
               let cb = pendingCallbacks.removeValue(forKey: reqID) {
                if (obj["ok"] as? Bool) == true,
                   let planObj = obj["plan"],
                   let planData = try? JSONSerialization.data(withJSONObject: planObj),
                   let planStr = String(data: planData, encoding: .utf8),
                   let plan = VLMRetouchPlan.parse(from: planStr) {
                    cb(.success(plan))
                } else {
                    let errMsg = (obj["error"] as? String) ?? "Invalid VLM response"
                    cb(.failure(WorkerError.remoteError(errMsg)))
                }
            }
        }
    }

    func shutdown() {
        queue.sync {
            guard let proc = process else { return }
            if proc.isRunning {
                let quitData = Data("{\"cmd\":\"quit\"}\n".utf8)
                try? stdinHandle?.write(contentsOf: quitData)
                proc.terminate()
            }
            process = nil
            stdinHandle = nil
            isReady = false
        }
    }
}
