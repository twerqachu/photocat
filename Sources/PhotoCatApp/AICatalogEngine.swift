import AppKit
import CPhotoCatCore
import Foundation
import Vision

enum AICatalogScope: String, CaseIterable, Identifiable, Sendable {
    case all = "All Photos"
    case currentView = "Current View"
    case selected = "Selected"
    var id: String { rawValue }
}

struct AICatalogCriteria: Equatable, Sendable {
    var scope: AICatalogScope = .all
    var reanalyzeExisting: Bool = false
    var detectSceneAndTags: Bool = true
    var detectQualityAndFocus: Bool = true
    var detectFacesAndEyes: Bool = true
    var detectLightingMood: Bool = true
    var detectBurstsAndDuplicates: Bool = true
    var customKeywords: String = ""
    var autoCreateAlbums: Bool = false
    var autoPickBest: Bool = false
    var autoRejectDefects: Bool = false

    var anyCriterionEnabled: Bool {
        detectSceneAndTags || detectQualityAndFocus || detectFacesAndEyes
            || detectLightingMood || detectBurstsAndDuplicates
    }
}

struct AICatalogPhotoAnalysis: @unchecked Sendable {
    let photoID: Int64
    let folderPath: String
    let dateTaken: String
    var category: String
    var tags: [String]
    var lighting: String
    var faceCount: Int
    var eyesClosed: Bool
    var sharpness: Float
    var aesthetic: Float
    var qualityBucket: String
    var burstGroup: Int
    var isBurstBest: Bool
    var featurePrint: VNFeaturePrintObservation?

    var toCRecord: pc_photo_ai_t {
        var r = pc_photo_ai_t()
        r.analyzed = 1
        writeCString(category, to: &r.category)
        writeCString(tags.prefix(8).joined(separator: ", "), to: &r.tags)
        writeCString(lighting, to: &r.lighting)
        r.face_count = Int32(faceCount)
        r.eyes_closed = eyesClosed ? 1 : 0
        r.sharpness = min(max(sharpness, 0), 1)
        r.aesthetic = min(max(aesthetic, 0), 1)
        writeCString(qualityBucket, to: &r.quality_bucket)
        r.burst_group = Int32(max(0, burstGroup))
        r.is_burst_best = isBurstBest ? 1 : 0
        return r
    }
}

enum AICatalogEngine {
    /// Analyzes a single photo using Apple Vision (ANE) + C11 scene analysis + Laplacian focus metric.
    static func analyze(photo: PhotoItem, criteria: AICatalogCriteria) -> AICatalogPhotoAnalysis? {
        let managedImg: ManagedImage? = {
            if !photo.thumbPath.isEmpty, FileManager.default.fileExists(atPath: photo.thumbPath) {
                if let img = ManagedImage.load(path: photo.thumbPath, maxDim: 384, halfSizeRaw: true) {
                    return img
                }
            }
            return ManagedImage.loadThumbnail(path: photo.path, maxDim: 384)
        }()

        guard let img = managedImg, let cg = img.toCGImage() else {
            return nil
        }

        let scene = img.analyzeScene()
        var category = "General"
        var tags: [String] = []
        var lighting = "Balanced"
        var faceCount = 0
        var eyesClosed = false
        var primaryFaceRect: CGRect? = nil
        var faceQualitySum: Float = 0
        var faceQualityCount: Int = 0
        var visionAesthetic: Float? = nil
        var featurePrint: VNFeaturePrintObservation? = nil

        var requests: [VNRequest] = []

        let classifyReq = VNClassifyImageRequest()
        if criteria.detectSceneAndTags {
            requests.append(classifyReq)
        }

        let faceLandmarksReq = VNDetectFaceLandmarksRequest()
        let faceQualityReq = VNDetectFaceCaptureQualityRequest()
        if criteria.detectFacesAndEyes {
            requests.append(faceLandmarksReq)
            requests.append(faceQualityReq)
        }

        let featurePrintReq = VNGenerateImageFeaturePrintRequest()
        if criteria.detectBurstsAndDuplicates {
            requests.append(featurePrintReq)
        }

        var aestheticsReqBox: AnyObject? = nil
        if criteria.detectQualityAndFocus {
            if #available(macOS 15.0, *) {
                let req = VNCalculateImageAestheticsScoresRequest()
                aestheticsReqBox = req
                requests.append(req)
            }
        }

        if !requests.isEmpty {
            let handler = VNImageRequestHandler(cgImage: cg, options: [:])
            try? handler.perform(requests)
        }

        // 1. Vision classification labels
        var rawLabels: [(String, Float)] = []
        if criteria.detectSceneAndTags, let obs = classifyReq.results {
            rawLabels = obs
                .filter { $0.confidence >= 0.12 }
                .prefix(16)
                .map { ($0.identifier.replacingOccurrences(of: "_", with: " ").lowercased(), $0.confidence) }
        }

        // 2. Faces, capture quality, and blink detection via Eye Aspect Ratio (EAR)
        if criteria.detectFacesAndEyes {
            if let faceObs = faceLandmarksReq.results {
                faceCount = faceObs.count
                if let largest = faceObs.max(by: { ($0.boundingBox.width * $0.boundingBox.height) < ($1.boundingBox.width * $1.boundingBox.height) }) {
                    primaryFaceRect = largest.boundingBox
                }
                for face in faceObs where face.boundingBox.width >= 0.06 {
                    if let lm = face.landmarks {
                        var closedEyes = 0
                        var checkedEyes = 0
                        if let left = lm.leftEye {
                            checkedEyes += 1
                            if eyeAspectRatio(left.normalizedPoints) < 0.145 {
                                closedEyes += 1
                            }
                        }
                        if let right = lm.rightEye {
                            checkedEyes += 1
                            if eyeAspectRatio(right.normalizedPoints) < 0.145 {
                                closedEyes += 1
                            }
                        }
                        if checkedEyes > 0 && closedEyes == checkedEyes {
                            eyesClosed = true
                        }
                    }
                }
            }
            if let qualObs = faceQualityReq.results {
                for f in qualObs {
                    if let q = f.faceCaptureQuality {
                        faceQualitySum += q
                        faceQualityCount += 1
                    }
                }
            }
        }

        // 3. Feature print for burst/duplicate clustering
        if criteria.detectBurstsAndDuplicates, let fp = featurePrintReq.results?.first {
            featurePrint = fp
        }

        // 4. Apple Vision aesthetics score (macOS 15+)
        if criteria.detectQualityAndFocus {
            if #available(macOS 15.0, *),
               let req = aestheticsReqBox as? VNCalculateImageAestheticsScoresRequest,
               let obs = req.results?.first {
                let norm = (obs.overallScore + 1.0) * 0.5
                visionAesthetic = min(max(norm, 0), 1)
            }
        }

        // 5. Laplacian focus sharpness (weighted on face if portrait, else center 60%)
        let sharpness: Float = criteria.detectQualityAndFocus
            ? measureSharpness(photo: photo, fallback: img, faceBBoxBottomLeft: primaryFaceRect)
            : 0.5

        // 6. Scene category mapping
        if criteria.detectSceneAndTags {
            let labelSet = Set(rawLabels.map(\.0))
            func hasAny(_ words: [String]) -> Bool {
                words.contains { w in labelSet.contains(where: { $0.contains(w) }) }
            }

            if faceCount >= 1 && (primaryFaceRect.map { $0.height >= 0.22 } ?? false) {
                category = "Portrait"
            } else if faceCount >= 2 || hasAny(["person", "people", "crowd", "portrait", "selfie", "child"]) {
                category = faceCount == 1 && scene.isPortraitLike ? "Portrait" : "People"
            } else if hasAny(["snow", "glacier", "ice", "winter", "ski", "alpine"]) {
                category = "Snow & Winter"
            } else if scene.isLowKey || hasAny(["night", "moon", "star", "neon", "firework"]) {
                category = "Night"
            } else if hasAny(["animal", "dog", "cat", "bird", "wildlife", "horse", "mammal"]) {
                category = "Animals"
            } else if hasAny(["food", "dish", "meal", "dessert", "coffee", "drink", "restaurant"]) {
                category = "Food"
            } else if hasAny(["building", "architecture", "city", "bridge", "tower", "interior", "room", "street"]) {
                category = "Architecture"
            } else if hasAny(["flower", "leaf", "macro", "insect", "close"]) {
                category = "Close-Up"
            } else if scene.isLandscapeLike || hasAny(["mountain", "sky", "lake", "ocean", "beach", "forest", "tree", "river", "valley", "landscape", "outdoor", "cloud", "sunset"]) {
                category = "Landscape"
            } else {
                category = "General"
            }

            // Build concise lowercase tags (max 8)
            var dedup: [String] = []
            func appendTag(_ raw: String) {
                let t = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !t.isEmpty, t.count >= 3, !dedup.contains(t), dedup.count < 8 else { return }
                dedup.append(t)
            }
            for (lbl, _) in rawLabels {
                appendTag(lbl)
            }
            if scene.skyRatio > 0.22 { appendTag("sky") }
            if scene.foliageRatio > 0.18 { appendTag("foliage") }
            if faceCount == 1 { appendTag("portrait") }
            else if faceCount >= 2 { appendTag("group") }
            if eyesClosed { appendTag("closed eyes") }
            tags = dedup
        } else if faceCount >= 1 {
            category = faceCount == 1 ? "Portrait" : "People"
        }

        // 7. Lighting & mood classification
        if criteria.detectLightingMood {
            let h = img.computeHistogram()
            if h.highlightClipPct > 5.0 {
                lighting = "Overexposed"
            } else if h.shadowClipPct > 14.0 && scene.meanLuma < 0.24 {
                lighting = "Underexposed"
            } else if scene.warmth > 0.10 && scene.meanLuma >= 0.28 && scene.meanLuma <= 0.72 {
                lighting = "Golden Hour"
            } else if scene.meanLuma > 0.62 {
                lighting = "Bright / Snow"
            } else if scene.isLowKey || scene.meanLuma < 0.26 {
                lighting = "Low-Key"
            } else if scene.warmth < -0.06 {
                lighting = "Cool"
            } else {
                lighting = "Balanced"
            }
        }

        // 8. Combined aesthetic score (0..1) using LAION Aesthetic V2 + Vision + Face Quality + Sharpness
        let c11Aesthetic: Float = {
            let drScore = min(max(scene.dynamicRange / 0.85, 0), 1)
            let lumaScore = 1.0 - min(abs(scene.meanLuma - 0.48) / 0.45, 1.0)
            let satScore = 1.0 - min(abs(scene.saturation - 0.34) / 0.45, 1.0)
            return min(max(0.35 * drScore + 0.35 * lumaScore + 0.30 * satScore, 0), 1)
        }()
        let laionNorm: Float? = {
            guard criteria.detectQualityAndFocus, AIEngine.hasAestheticModel,
                  let score = AIEngine.predictAesthetic(image: img) else { return nil }
            return min(max((score - 3.5) / 4.0, 0), 1)
        }()
        let meanFaceQ: Float? = faceQualityCount > 0 ? (faceQualitySum / Float(faceQualityCount)) : nil
        var aesthetic: Float = {
            if let ln = laionNorm {
                if let va = visionAesthetic {
                    if let fq = meanFaceQ {
                        return min(max(ln * 0.40 + va * 0.25 + fq * 0.20 + sharpness * 0.15, 0), 1)
                    }
                    return min(max(ln * 0.48 + va * 0.30 + sharpness * 0.22, 0), 1)
                }
                if let fq = meanFaceQ {
                    return min(max(ln * 0.50 + fq * 0.25 + sharpness * 0.25, 0), 1)
                }
                return min(max(ln * 0.60 + sharpness * 0.25 + c11Aesthetic * 0.15, 0), 1)
            }
            if let va = visionAesthetic {
                if let fq = meanFaceQ {
                    return min(max(va * 0.55 + fq * 0.25 + sharpness * 0.20, 0), 1)
                }
                return min(max(va * 0.70 + sharpness * 0.30, 0), 1)
            }
            if let fq = meanFaceQ {
                return min(max(c11Aesthetic * 0.45 + fq * 0.30 + sharpness * 0.25, 0), 1)
            }
            return min(max(c11Aesthetic * 0.55 + sharpness * 0.45, 0), 1)
        }()
        if eyesClosed {
            aesthetic = max(0, aesthetic - 0.25)
        }

        // 9. Quality bucket
        let qualityBucket: String
        if criteria.detectFacesAndEyes && eyesClosed {
            qualityBucket = "Blinked"
        } else if criteria.detectQualityAndFocus && sharpness < 0.22 {
            qualityBucket = "Blurry"
        } else if (criteria.detectQualityAndFocus || criteria.detectFacesAndEyes)
            && aesthetic >= 0.62 && sharpness >= 0.40 {
            qualityBucket = "Best"
        } else {
            qualityBucket = "Good"
        }

        return AICatalogPhotoAnalysis(
            photoID: photo.id,
            folderPath: photo.folderPath,
            dateTaken: photo.dateTaken,
            category: category,
            tags: tags,
            lighting: lighting,
            faceCount: faceCount,
            eyesClosed: eyesClosed,
            sharpness: sharpness,
            aesthetic: aesthetic,
            qualityBucket: qualityBucket,
            burstGroup: 0,
            isBurstBest: false,
            featurePrint: featurePrint
        )
    }

    /// Clusters near-duplicate / burst frames using Vision feature print distance within each folder.
    static func clusterBursts(items: inout [AICatalogPhotoAnalysis], threshold: Float = 0.52) {
        let groupedIndices = Dictionary(grouping: items.indices) { items[$0].folderPath }
        var nextGroupID = 1

        for (_, indices) in groupedIndices {
            let sorted = indices.sorted { a, b in
                let da = items[a].dateTaken
                let db = items[b].dateTaken
                if da != db { return da < db }
                return items[a].photoID < items[b].photoID
            }

            var parent = Array(0..<sorted.count)
            func find(_ x: Int) -> Int {
                var r = x
                while parent[r] != r { r = parent[r] }
                var cur = x
                while parent[cur] != r {
                    let nxt = parent[cur]
                    parent[cur] = r
                    cur = nxt
                }
                return r
            }
            func union(_ a: Int, _ b: Int) {
                let ra = find(a), rb = find(b)
                if ra != rb { parent[ra] = rb }
            }

            for i in 0..<sorted.count {
                guard let fpA = items[sorted[i]].featurePrint else { continue }
                let end = min(sorted.count, i + 9)
                for j in (i + 1)..<end {
                    guard let fpB = items[sorted[j]].featurePrint else { continue }
                    var dist: Float = 99
                    if (try? fpA.computeDistance(&dist, to: fpB)) != nil, dist < threshold {
                        union(i, j)
                    }
                }
            }

            let components = Dictionary(grouping: 0..<sorted.count) { find($0) }
            for (_, members) in components where members.count >= 2 {
                let gid = nextGroupID
                nextGroupID += 1
                var bestMemberIdx = sorted[members[0]]
                var bestScore: Float = -Float.greatestFiniteMagnitude
                for m in members {
                    let idx = sorted[m]
                    items[idx].burstGroup = gid
                    items[idx].isBurstBest = false
                    let score = items[idx].sharpness * 0.45
                        + items[idx].aesthetic * 0.45
                        + (items[idx].eyesClosed ? -0.40 : 0.10)
                    if score > bestScore {
                        bestScore = score
                        bestMemberIdx = idx
                    }
                }
                items[bestMemberIdx].isBurstBest = true
            }
        }
    }

    /// Returns true if the analysis matches any comma- or whitespace-separated user criteria keyword.
    static func matchesCustomKeywords(_ query: String, analysis: AICatalogPhotoAnalysis) -> Bool {
        let tokens = query
            .lowercased()
            .components(separatedBy: CharacterSet(charactersIn: ",;").union(.whitespacesAndNewlines))
            .filter { $0.count >= 2 }
        guard !tokens.isEmpty else { return false }
        let haystack = ([analysis.category, analysis.lighting, analysis.qualityBucket] + analysis.tags)
            .joined(separator: " ")
            .lowercased()
        return tokens.contains { haystack.contains($0) }
    }

    private static func eyeAspectRatio(_ pts: [CGPoint]) -> CGFloat {
        guard pts.count >= 6 else { return 1.0 }
        func dist(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
            hypot(a.x - b.x, a.y - b.y)
        }
        let width = dist(pts[0], pts[3])
        guard width > 1e-4 else { return 1.0 }
        let h1 = dist(pts[1], pts[5])
        let h2 = dist(pts[2], pts[4])
        return (h1 + h2) / (2.0 * width)
    }

    /// Focus of the sharpest parts of the photo [0..1], on the face region if there is one.
    ///
    /// A 384 px thumbnail looks sharp even when the photo is not, so this uses the ~1400 px preview. Each
    /// textured tile gets Laplacian energy / contrast, and the 90th percentile is taken: a sharp subject on
    /// a smooth background scores high. On sample Sony RAWs sharp frames gave 0.41-1.7, the same frames
    /// blurred by 1 px 0.12-0.39 and by 2 px 0.06-0.16.
    static func measureSharpness(photo: PhotoItem, fallback: ManagedImage, faceBBoxBottomLeft: CGRect?) -> Float {
        let image = ManagedImage.loadFastPreview(path: photo.path, maxDim: 1400) ?? fallback
        return sharpness(of: image, faceBBoxBottomLeft: faceBBoxBottomLeft)
    }

    static func sharpness(of image: ManagedImage, faceBBoxBottomLeft: CGRect?) -> Float {
        let w = image.width
        let h = image.height
        guard w >= 32, h >= 32, let px = image.ptr.pointee.pixels else { return 0.5 }

        var x0 = 1, y0 = 1, x1 = w - 1, y1 = h - 1
        if let bb = faceBBoxBottomLeft, bb.width > 0.04, bb.height > 0.04 {
            // Convert Vision bottom-left normalized bbox to top-left pixel coords
            x0 = max(1, min(w - 2, Int(bb.minX * CGFloat(w))))
            x1 = max(x0 + 1, min(w - 1, Int(bb.maxX * CGFloat(w))))
            y0 = max(1, min(h - 2, Int((1.0 - bb.maxY) * CGFloat(h))))
            y1 = max(y0 + 1, min(h - 1, Int((1.0 - bb.minY) * CGFloat(h))))
        }

        func luma(_ x: Int, _ y: Int) -> Float {
            let i = (y * w + x) * 4
            return 0.2126 * px[i] + 0.7152 * px[i + 1] + 0.0722 * px[i + 2]
        }

        let tile = max(8, min(max(w, h) / 28, min(x1 - x0, y1 - y0) / 4))
        var scores: [Float] = []
        for ty in stride(from: y0, through: y1 - tile, by: tile) {
            for tx in stride(from: x0, through: x1 - tile, by: tile) {
                var sum: Float = 0, sum2: Float = 0, lap2: Float = 0
                for y in ty..<(ty + tile) {
                    for x in tx..<(tx + tile) {
                        let c = luma(x, y)
                        let lap = luma(x - 1, y) + luma(x + 1, y) + luma(x, y - 1) + luma(x, y + 1) - 4 * c
                        sum += c
                        sum2 += c * c
                        lap2 += lap * lap
                    }
                }
                let n = Float(tile * tile)
                let contrast = max(0, sum2 / n - (sum / n) * (sum / n)).squareRoot()
                if contrast > 0.03 { scores.append((lap2 / n).squareRoot() / contrast) }
            }
        }
        // Nothing with enough texture to judge focus by
        guard scores.count >= 4 else { return 0.5 }
        scores.sort()
        let v = max(scores[Int(Float(scores.count) * 0.9)], 1e-4)
        // Log scale: 0.10 (clearly blurred) -> 0, 0.80 (crisp) -> 1
        return min(max((log(v) - log(0.10)) / (log(0.80) - log(0.10)), 0), 1)
    }
}
