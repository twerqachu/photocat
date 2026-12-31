import AppKit
import CPhotoCatCore
import Foundation

enum AIMagicScope: String, CaseIterable, Identifiable, Sendable {
    case all = "All Photos"
    case currentView = "Current View"
    case selected = "Selected"
    var id: String { rawValue }
}

struct AIMagicOptions: Equatable, Sendable {
    var scope: AIMagicScope = .currentView
    var enhancePhotos: Bool = true
    var overwriteExistingEdits: Bool = false
    var recommendCull: Bool = true
    var autoApplyFlagsAndRatings: Bool = false
    var deepAestheticCandidateRanking: Bool = false
    var autoMultiLayer: Bool = true
}

enum AIMagicVerdict: String, CaseIterable, Identifiable, Sendable {
    case keep = "Keep"
    case maybe = "Review"
    case remove = "Remove"
    var id: String { rawValue }
}

struct AIMagicPhotoResult: Identifiable, @unchecked Sendable {
    let id: Int64
    let filename: String
    let thumbPath: String
    let category: String
    let lighting: String
    let laionScore: Float // 1.0...10.0
    let sharpness: Float  // 0...1
    let compositeScore: Float // 0...1
    let faceCount: Int
    let eyesClosed: Bool
    var burstGroup: Int
    var isBurstBest: Bool
    var verdict: AIMagicVerdict
    var verdictReason: String
    var suggestedFlag: Int   // 1 Pick / 0 None / -1 Reject
    var suggestedRating: Int // 0...5
    let enhanced: Bool
    let chosenLookName: String
    let editSummary: String
    let beforeParams: pc_edit_params_t
    let afterParams: pc_edit_params_t
    let beforeFlag: Int
    let beforeRating: Int
}

struct AIMagicReport: Sendable {
    var results: [AIMagicPhotoResult]
    let durationSeconds: Double
    let usedLAIONModel: Bool

    var keepCount: Int { results.filter { $0.verdict == .keep }.count }
    var removeCount: Int { results.filter { $0.verdict == .remove }.count }
    var maybeCount: Int { results.filter { $0.verdict == .maybe }.count }
    var enhancedCount: Int { results.filter { $0.enhanced }.count }
    var avgLAIONScore: Float {
        guard !results.isEmpty else { return 0 }
        return results.reduce(0) { $0 + $1.laionScore } / Float(results.count)
    }
}

/// What a run changed, stored next to the catalog so it can be reverted later
struct AIMagicUndoLog: Codable, Sendable {
    struct Entry: Codable, Sendable {
        let photoID: Int64
        let beforeEdits: String?   // nil if the run did not touch the edits
        let afterEdits: String?
        let beforePresetID: Int64
        let beforePresetAmount: Float
        let beforeFlag: Int
        let beforeRating: Int
        var appliedFlag: Int
        var appliedRating: Int
    }

    var entries: [Entry]

    init(results: [AIMagicPhotoResult], presetsBefore: [Int64: (Int64, Float)], flagsApplied: Bool) {
        entries = results.map { res in
            let preset = presetsBefore[res.id] ?? (0, 1.0)
            return Entry(
                photoID: res.id,
                beforeEdits: res.enhanced ? res.beforeParams.jsonString : nil,
                afterEdits: res.enhanced ? Self.stored(res.afterParams) : nil,
                beforePresetID: preset.0,
                beforePresetAmount: preset.1,
                beforeFlag: res.beforeFlag,
                beforeRating: res.beforeRating,
                appliedFlag: flagsApplied ? res.suggestedFlag : res.beforeFlag,
                appliedRating: flagsApplied && res.suggestedRating > 0 ? res.suggestedRating : res.beforeRating
            )
        }
    }

    /// Edits as they read back from the catalog, for an exact comparison
    private static func stored(_ params: pc_edit_params_t) -> String? {
        params.jsonString.flatMap { pc_edit_params_t(json: $0) }?.jsonString
    }

    static func load(from url: URL) -> AIMagicUndoLog? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(AIMagicUndoLog.self, from: data)
    }

    func save(to url: URL) {
        try? JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}

struct AIMagicInterimEntry: @unchecked Sendable {
    let photo: PhotoItem
    var analysis: AICatalogPhotoAnalysis
    let meanLuma: Float
    let laionScore: Float
    let compositeScore: Float
    let enhanced: Bool
    let chosenLookName: String
    let editSummary: String
    let beforeParams: pc_edit_params_t
    let afterParams: pc_edit_params_t
    let usedLAION: Bool
}

enum AIMagicEngine {
    static func fullCriteria() -> AICatalogCriteria {
        var c = AICatalogCriteria()
        c.detectSceneAndTags = true
        c.detectQualityAndFocus = true
        c.detectFacesAndEyes = true
        c.detectLightingMood = true
        c.detectBurstsAndDuplicates = true
        return c
    }

    /// Processes a single photo: Vision + C11 scene analysis + HuggingFace LAION Aesthetic V2
    /// + best-candidate auto-retouch with portrait cleanup and highlight clipping guard.
    static func processPhoto(
        photo: PhotoItem,
        existingParams: pc_edit_params_t,
        options: AIMagicOptions
    ) -> AIMagicInterimEntry? {
        let loadedImg: ManagedImage? = {
            if !photo.thumbPath.isEmpty, FileManager.default.fileExists(atPath: photo.thumbPath) {
                if let img = ManagedImage.load(path: photo.thumbPath, maxDim: 512, halfSizeRaw: true) {
                    return img
                }
            }
            return ManagedImage.loadThumbnail(path: photo.path, maxDim: 512)
        }()

        guard let img = loadedImg else { return nil }

        let scene = img.analyzeScene()
        let baseHist = img.computeHistogram()
        let criteria = fullCriteria()
        let analysis = AICatalogEngine.analyze(photo: photo, criteria: criteria) ?? AICatalogPhotoAnalysis(
            photoID: photo.id,
            folderPath: photo.folderPath,
            dateTaken: photo.dateTaken,
            category: scene.isPortraitLike ? "Portrait" : (scene.isLandscapeLike ? "Landscape" : "General"),
            tags: [],
            lighting: scene.isLowKey ? "Low-Key" : (scene.meanLuma > 0.62 ? "Bright / Snow" : "Balanced"),
            faceCount: 0,
            eyesClosed: false,
            sharpness: 0.5,
            aesthetic: 0.5,
            qualityBucket: "Good",
            burstGroup: 0,
            isBurstBest: false,
            featurePrint: nil
        )

        // HuggingFace LAION Improved Aesthetic Predictor V2 score (1..10) on top of CLIP ViT-L/14
        let usedLAION: Bool
        let laionScore: Float
        if AIEngine.hasAestheticModel, let raw = AIEngine.predictAesthetic(image: img) {
            laionScore = min(max(raw, 1.0), 10.0)
            usedLAION = true
        } else {
            laionScore = min(max(3.8 + analysis.aesthetic * 3.8, 1.0), 10.0)
            usedLAION = false
        }

        let laionNorm = min(max((laionScore - 3.5) / 4.0, 0), 1)
        let compositeRaw: Float
        if analysis.faceCount > 0 {
            compositeRaw = 0.42 * laionNorm + 0.30 * analysis.sharpness + 0.28 * analysis.aesthetic
                - (analysis.eyesClosed ? 0.32 : 0.0)
        } else {
            compositeRaw = 0.50 * laionNorm + 0.28 * analysis.sharpness + 0.22 * analysis.aesthetic
        }
        let compositeScore = min(max(compositeRaw, 0), 1)

        let existingBox = EditParamsBox(existingParams)
        let chosenBox = EditParamsBox(existingParams)
        var enhanced = false
        var chosenLookName = "Original"
        var editSummary = "Unchanged"

        if options.enhancePhotos && (options.overwriteExistingEdits || !photo.isEdited) {
            let result = computeBestEnhancement(
                img: img,
                iso: photo.iso,
                scene: scene,
                baseHist: baseHist,
                analysis: analysis,
                existingBox: existingBox,
                outBox: chosenBox,
                deepRanking: options.deepAestheticCandidateRanking,
                autoMultiLayer: options.autoMultiLayer
            )
            chosenLookName = result.lookName
            editSummary = result.summary
            enhanced = true
        }

        return AIMagicInterimEntry(
            photo: photo,
            analysis: analysis,
            meanLuma: scene.meanLuma,
            laionScore: laionScore,
            compositeScore: compositeScore,
            enhanced: enhanced,
            chosenLookName: chosenLookName,
            editSummary: editSummary,
            beforeParams: existingBox.value,
            afterParams: chosenBox.value,
            usedLAION: usedLAION
        )
    }

    static func candidateStyles(for analysis: AICatalogPhotoAnalysis) -> [RSFNetStyle] {
        let preferred: [RSFNetStyle]
        if analysis.category == "Portrait" {
            preferred = [.adaintPPR10kA, .seplutPPR10kA]
        } else if analysis.category == "People" {
            preferred = [.adaintPPR10kA, .adaintFivek]
        } else if analysis.category == "Snow & Winter" || analysis.lighting == "Bright / Snow" {
            preferred = [.adaintFivek, .seplutFivek]
        } else if analysis.category == "Landscape" || analysis.category == "Architecture" {
            preferred = [.adaintFivek, .seplutFivek]
        } else if analysis.category == "Night" || analysis.lighting == "Low-Key" {
            preferred = [.seplutFivek, .adaintFivek]
        } else {
            preferred = [.adaintFivek, .seplutFivek]
        }
        let avail = preferred.filter { $0.isAvailable }
        if !avail.isEmpty {
            return Array(avail.prefix(2))
        }
        return Array(RSFNetStyle.availableCases.prefix(2))
    }

    private static func applySceneRefinements(
        _ p: inout pc_edit_params_t,
        scene: SceneAnalysis,
        baseHist: HistogramData,
        analysis: AICatalogPhotoAnalysis,
        tagsOut: inout [String]
    ) {
        if analysis.lighting == "Bright / Snow" || analysis.lighting == "Overexposed" || baseHist.highlightClipPct > 2.0 {
            p.enabled_tools |= UInt32(PC_TOOL_DEVELOP)
            p.highlights = min(p.highlights, analysis.lighting == "Overexposed" ? -42 : -28)
            p.whites = min(p.whites, -12)
            tagsOut.append("Hi \(Int(p.highlights))")
        } else if analysis.lighting == "Underexposed" || scene.meanLuma < 0.25 {
            p.enabled_tools |= UInt32(PC_TOOL_DEVELOP)
            let lift: Float = scene.meanLuma < 0.16 ? 0.45 : 0.28
            p.exposure = max(p.exposure, lift)
            p.shadows = max(p.shadows, 28)
            tagsOut.append(String(format: "+%.2f EV", p.exposure))
        }

        if analysis.category == "Night" || analysis.lighting == "Low-Key" {
            p.enabled_tools |= UInt32(PC_TOOL_DENOISE)
            p.denoise_luma = max(p.denoise_luma, 22)
            p.denoise_color = max(p.denoise_color, 26)
            tagsOut.append("Denoise")
        }

        if analysis.category == "Landscape" || analysis.category == "Architecture" {
            p.enabled_tools |= UInt32(PC_TOOL_STRUCTURE) | UInt32(PC_TOOL_LANDSCAPE)
            p.structure_amount = max(p.structure_amount, 10)
            p.dehaze = max(p.dehaze, 8)
            tagsOut.append("Crisp")
        }
    }

    private static func applySubtlePortraitCleanup(
        _ p: inout pc_edit_params_t,
        img: ManagedImage,
        tagsOut: inout [String]
    ) {
        guard let cg = img.toCGImage(), let report = PortraitAdvisor.analyze(cgImage: cg, managedImage: img) else {
            return
        }
        var didAny = false
        p.portrait_face = report.face

        // Heal confident blemishes only (up to 8 spots)
        var keepSpots: [pc_heal_spot_t] = []
        for (i, spot) in report.blemishSpots.enumerated() {
            let conf = i < report.blemishConfidences.count ? report.blemishConfidences[i] : 0.5
            if conf >= 0.45 && keepSpots.count < 8 {
                keepSpots.append(spot)
            }
        }
        if !keepSpots.isEmpty {
            p.portrait_blemish_amount = 90
            withUnsafeMutablePointer(to: &p.heal_spots) { ptr in
                let base = UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: pc_heal_spot_t.self)
                for i in 0..<keepSpots.count { base[i] = keepSpots[i] }
            }
            p.heal_spot_count = Int32(keepSpots.count)
            didAny = true
        }
        if report.eyeDimness > 0.24 {
            p.portrait_eye_enhance = min(45, max(28, (report.eyeDimness * 70).rounded()))
            didAny = true
        }
        if report.undereyeDarkness > 0.28 {
            p.portrait_undereye = min(38, max(22, (report.undereyeDarkness * 60).rounded()))
            didAny = true
        }
        if report.faceUnderexposure > 0.26 {
            p.portrait_face_light = min(36, max(18, (report.faceUnderexposure * 55).rounded()))
            didAny = true
        }
        if didAny {
            p.enabled_tools |= UInt32(PC_TOOL_PORTRAIT)
            tagsOut.append("Portrait")
        }
    }

    private static func scoreRenderedCandidate(
        rendered: ManagedImage,
        baseHist: HistogramData,
        deepRanking: Bool
    ) -> Float {
        let s = rendered.analyzeScene()
        let h = rendered.computeHistogram()
        let dr = min(max(s.dynamicRange / 0.85, 0), 1)
        let lumaBal = 1.0 - min(abs(s.meanLuma - 0.47) / 0.45, 1.0)
        let satBal = 1.0 - min(abs(s.saturation - 0.36) / 0.42, 1.0)
        let hiDelta = max(0, h.highlightClipPct - baseHist.highlightClipPct)
        let shDelta = max(0, h.shadowClipPct - baseHist.shadowClipPct)
        let clipPenalty = min(0.55, hiDelta * 0.06 + shDelta * 0.03)
        var total = 0.38 * dr + 0.34 * lumaBal + 0.28 * satBal - clipPenalty

        if deepRanking, AIEngine.hasAestheticModel, let aes = AIEngine.predictAesthetic(image: rendered) {
            let norm = min(max((aes - 3.5) / 4.0, 0), 1)
            total = total * 0.55 + norm * 0.45
        }
        return total
    }

    private final class EditParamsBox {
        var value: pc_edit_params_t
        init(_ initial: pc_edit_params_t) { self.value = initial }
        func setNeutralPreservingGeometry(from src: UnsafePointer<pc_edit_params_t>) {
            pc_edit_params_default(&value)
            value.crop_x = src.pointee.crop_x
            value.crop_y = src.pointee.crop_y
            value.crop_w = src.pointee.crop_w
            value.crop_h = src.pointee.crop_h
            value.straighten = src.pointee.straighten
            value.rotate_steps = src.pointee.rotate_steps
            value.flip_h = src.pointee.flip_h
            value.flip_v = src.pointee.flip_v
            let crop = UInt32(PC_TOOL_CROP)
            value.enabled_tools = (value.enabled_tools & ~crop) | (src.pointee.enabled_tools & crop)
        }
    }

    private static func applyAutoMultiLayers(
        _ p: inout pc_edit_params_t,
        img: ManagedImage,
        iso: Int,
        scaleOpacity: Float,
        tagsOut: inout [String]
    ) {
        let subjectID = UInt32.random(in: 1...UInt32.max)
        let alpha = SubjectMask.detect(in: img)
        SubjectMask.store(alpha, for: subjectID)
        let report = img.generateAutoLayers(
            iso: iso,
            subjectMaskID: alpha == nil ? 0 : subjectID,
            face: p.portrait_face.valid != 0 ? p.portrait_face : nil,
            params: &p
        )
        let added = Int(report.layers_added)
        guard added > 0 else { return }
        if scaleOpacity < 0.999 {
            let count = Int(p.mask_count)
            for i in 0..<count {
                var m = p.maskLayer(at: i)
                if m.is_auto != 0 {
                    m.opacity = max(20, min(100, m.opacity * scaleOpacity))
                    p.setMaskLayer(m, at: i)
                }
            }
        }
        tagsOut.append("Layers(\(added))")
    }

    private static func computeBestEnhancement(
        img: ManagedImage,
        iso: Int,
        scene: SceneAnalysis,
        baseHist: HistogramData,
        analysis: AICatalogPhotoAnalysis,
        existingBox: EditParamsBox,
        outBox: EditParamsBox,
        deepRanking: Bool,
        autoMultiLayer: Bool
    ) -> (lookName: String, summary: String) {
        let evalSrc: ManagedImage = img.resized(maxDim: 256) ?? img
        let candidates = candidateStyles(for: analysis)

        if !candidates.isEmpty {
            let bestBox = outBox
            withUnsafePointer(to: &existingBox.value) { bestBox.setNeutralPreservingGeometry(from: $0) }
            let candBox = EditParamsBox(pc_edit_params_t.makeDefault())
            var bestScore: Float = -Float.greatestFiniteMagnitude
            var bestLook = candidates[0].shortLabel
            var bestTags: [String] = []

            let defaultAmt: Float = {
                if analysis.category == "Snow & Winter" || analysis.lighting == "Bright / Snow" || analysis.lighting == "Overexposed" {
                    return 72
                }
                if analysis.category == "Portrait" {
                    return 84
                }
                return 80
            }()

            for style in candidates {
                withUnsafePointer(to: &existingBox.value) { candBox.setNeutralPreservingGeometry(from: $0) }
                var tags: [String] = []
                candBox.value.enabled_tools |= UInt32(PC_TOOL_AI_RETOUCH)
                candBox.value.rsfnet_style = style.rawValue
                candBox.value.rsfnet_amount = defaultAmt
                applySceneRefinements(&candBox.value, scene: scene, baseHist: baseHist, analysis: analysis, tagsOut: &tags)

                let candScore: Float
                if let out = withUnsafePointer(to: &candBox.value, { evalSrc.process(paramsPtr: $0, applyCrop: false) }) {
                    candScore = scoreRenderedCandidate(rendered: out, baseHist: baseHist, deepRanking: deepRanking)
                } else {
                    candScore = 0
                }
                if candScore > bestScore {
                    bestScore = candScore
                    bestBox.value = candBox.value
                    bestLook = "\(style.shortLabel) · \(Int(defaultAmt))%"
                    bestTags = tags
                }
            }

            // Subtle natural portrait cleanup on winning candidate
            if analysis.faceCount >= 1 {
                applySubtlePortraitCleanup(&bestBox.value, img: img, tagsOut: &bestTags)
            }

            if autoMultiLayer {
                applyAutoMultiLayers(&bestBox.value, img: img, iso: iso, scaleOpacity: 0.75, tagsOut: &bestTags)
            }
            bestBox.value.followGeometry(from: nil, photoSize: img.size) // found on the whole photo

            // Highlight clipping guard
            if let check = withUnsafePointer(to: &bestBox.value, { evalSrc.process(paramsPtr: $0, applyCrop: false) }) {
                let ch = check.computeHistogram()
                if ch.highlightClipPct - baseHist.highlightClipPct > 2.5 {
                    bestBox.value.enabled_tools |= UInt32(PC_TOOL_DEVELOP)
                    bestBox.value.highlights = max(-85, bestBox.value.highlights - 25)
                    bestBox.value.exposure = max(-1.5, bestBox.value.exposure - 0.15)
                    bestBox.value.rsfnet_amount = min(bestBox.value.rsfnet_amount, 72)
                    bestTags.append("HiGuard")
                }
            }

            let summary = bestTags.isEmpty ? "AI balanced tone" : bestTags.joined(separator: " · ")
            return (bestLook, summary)
        }

        // Fallback when neural retouch models aren't present
        if AIEngine.isAvailable, let pred = AIEngine.predict(image: evalSrc, styleID: Int32(PC_AI_STYLE_AUTO)) {
            withUnsafePointer(to: &existingBox.value) { outBox.setNeutralPreservingGeometry(from: $0) }
            withUnsafePointer(to: pred.params) { targetPtr in
                withUnsafeMutablePointer(to: &outBox.value) { basePtr in
                    pc_edit_params_blend(basePtr, targetPtr, 0.90, basePtr)
                }
            }
            var tags: [String] = []
            applySceneRefinements(&outBox.value, scene: scene, baseHist: baseHist, analysis: analysis, tagsOut: &tags)
            if analysis.faceCount >= 1 {
                applySubtlePortraitCleanup(&outBox.value, img: img, tagsOut: &tags)
            }
            if autoMultiLayer {
                applyAutoMultiLayers(&outBox.value, img: img, iso: iso, scaleOpacity: 0.75, tagsOut: &tags)
            }
            outBox.value.followGeometry(from: nil, photoSize: img.size) // found on the whole photo
            let summary = tags.isEmpty ? pred.sceneSummary : tags.joined(separator: " · ")
            return ("AI Auto", summary)
        }

        // Pure C11 scene-adaptive fallback
        withUnsafePointer(to: &existingBox.value) { outBox.setNeutralPreservingGeometry(from: $0) }
        outBox.value.enabled_tools |= UInt32(PC_TOOL_DEVELOP)
        var tags: [String] = []
        let evDelta = max(-0.6, min(0.7, (0.46 - scene.meanLuma) * 1.4))
        if abs(evDelta) >= 0.08 {
            outBox.value.exposure = (evDelta * 20).rounded() / 20
            tags.append(String(format: "%+.2f EV", outBox.value.exposure))
        }
        outBox.value.contrast = scene.dynamicRange < 0.55 ? 16 : 6
        outBox.value.highlights = (scene.meanLuma > 0.58 || baseHist.highlightClipPct > 1.5) ? -32 : -12
        outBox.value.shadows = scene.meanLuma < 0.42 ? 26 : 12
        outBox.value.vibrance = scene.saturation < 0.30 ? 16 : 6
        if scene.isLandscapeLike {
            outBox.value.enabled_tools |= UInt32(PC_TOOL_STRUCTURE) | UInt32(PC_TOOL_LANDSCAPE)
            outBox.value.structure_amount = 10
            outBox.value.dehaze = 8
            tags.append("Landscape")
        }
        applySceneRefinements(&outBox.value, scene: scene, baseHist: baseHist, analysis: analysis, tagsOut: &tags)
        if analysis.faceCount >= 1 {
            applySubtlePortraitCleanup(&outBox.value, img: img, tagsOut: &tags)
        }
        if autoMultiLayer {
            applyAutoMultiLayers(&outBox.value, img: img, iso: iso, scaleOpacity: 1.0, tagsOut: &tags)
        }
        outBox.value.followGeometry(from: nil, photoSize: img.size) // found on the whole photo
        let summary = tags.isEmpty ? "Balanced tone" : tags.joined(separator: " · ")
        return ("Auto Tone", summary)
    }

    /// Runs burst clustering across all analyzed entries and computes Keep / Review / Remove verdicts.
    static func finalizeVerdicts(entries: inout [AIMagicInterimEntry]) -> [AIMagicPhotoResult] {
        var analyses = entries.map(\.analysis)
        AICatalogEngine.clusterBursts(items: &analyses)

        var results: [AIMagicPhotoResult] = []
        results.reserveCapacity(entries.count)

        for i in entries.indices {
            entries[i].analysis = analyses[i]
            let e = entries[i]
            let a = e.analysis

            let verdict: AIMagicVerdict
            let reason: String
            let flag: Int
            let rating: Int

            if a.eyesClosed {
                verdict = .remove
                reason = "Closed eyes"
                flag = Int(PC_FLAG_REJECTED)
                rating = 1
            } else if a.sharpness < 0.20 {
                verdict = .remove
                reason = "Blurry focus (\(Int((a.sharpness * 100).rounded()))%)"
                flag = Int(PC_FLAG_REJECTED)
                rating = 1
            } else if e.meanLuma < 0.06 || e.meanLuma > 0.94 {
                verdict = .remove
                reason = "Extreme exposure"
                flag = Int(PC_FLAG_REJECTED)
                rating = 1
            } else if a.burstGroup > 0 && !a.isBurstBest {
                verdict = .remove
                reason = "Burst duplicate · better frame exists"
                flag = Int(PC_FLAG_REJECTED)
                rating = 2
            } else if e.laionScore < 4.5 && e.compositeScore < 0.40 {
                verdict = .remove
                reason = String(format: "Low aesthetic (%.1f/10)", e.laionScore)
                flag = Int(PC_FLAG_REJECTED)
                rating = 1
            } else if a.burstGroup > 0 && a.isBurstBest && a.sharpness >= 0.28 && !a.eyesClosed {
                verdict = .keep
                reason = String(format: "Best in burst · %.1f/10", e.laionScore)
                flag = Int(PC_FLAG_PICKED)
                rating = e.compositeScore >= 0.72 ? 5 : 4
            } else if e.compositeScore >= 0.60 && a.sharpness >= 0.34 && !a.eyesClosed {
                verdict = .keep
                reason = String(format: "Standout · %.1f/10", e.laionScore)
                flag = Int(PC_FLAG_PICKED)
                rating = e.compositeScore >= 0.75 ? 5 : 4
            } else {
                verdict = .maybe
                reason = String(format: "%@ · %.1f/10", a.category, e.laionScore)
                flag = Int(PC_FLAG_NONE)
                rating = e.compositeScore >= 0.48 ? 3 : 0
            }

            results.append(AIMagicPhotoResult(
                id: e.photo.id,
                filename: e.photo.filename,
                thumbPath: e.photo.thumbPath,
                category: a.category,
                lighting: a.lighting,
                laionScore: e.laionScore,
                sharpness: a.sharpness,
                compositeScore: e.compositeScore,
                faceCount: a.faceCount,
                eyesClosed: a.eyesClosed,
                burstGroup: a.burstGroup,
                isBurstBest: a.isBurstBest,
                verdict: verdict,
                verdictReason: reason,
                suggestedFlag: flag,
                suggestedRating: rating,
                enhanced: e.enhanced,
                chosenLookName: e.chosenLookName,
                editSummary: e.editSummary,
                beforeParams: e.beforeParams,
                afterParams: e.afterParams,
                beforeFlag: e.photo.flag,
                beforeRating: e.photo.rating
            ))
        }

        return results.sorted {
            if $0.verdict != $1.verdict {
                let order: [AIMagicVerdict: Int] = [.keep: 0, .maybe: 1, .remove: 2]
                return (order[$0.verdict] ?? 1) < (order[$1.verdict] ?? 1)
            }
            return $0.compositeScore > $1.compositeScore
        }
    }
}
