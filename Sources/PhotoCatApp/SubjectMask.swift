import CoreGraphics
import CPhotoCatCore
import Foundation
import Vision

/// AI Subject masks keep only their id and settings in the catalog. The alpha itself is worked out from
/// the photo with Apple Vision, once per mask and app launch, right before the first render that needs it.
enum SubjectMask {
    private static let lock = NSLock()

    struct Alpha {
        var bytes: [UInt8]
        var width: Int
        var height: Int
    }

    /// Makes every enabled AI Subject mask in `params` renderable. `source` must be the whole, uncropped photo.
    static func prepare(_ params: UnsafePointer<pc_edit_params_t>, source: ManagedImage) {
        guard (params.pointee.enabled_tools & UInt32(PC_TOOL_MASKS)) != 0 else { return }
        let count = max(0, min(Int(params.pointee.mask_count), Int(PC_MAX_MASKS)))
        guard count > 0 else { return }
        var missing: [UInt32] = []
        for i in 0..<count {
            let layer = params.pointee.maskLayer(at: i)
            if layer.enabled != 0, layer.type == Int32(PC_MASK_AI_SUBJECT), pc_mask_has_ai_alpha(layer.id) == 0 {
                missing.append(layer.id)
            }
        }
        guard !missing.isEmpty else { return }

        lock.lock()
        defer { lock.unlock() }
        missing.removeAll { pc_mask_has_ai_alpha($0) != 0 }
        guard !missing.isEmpty else { return }
        let alpha = detect(in: source)
        missing.forEach { store(alpha, for: $0) }
    }

    /// Vision's foreground mask, or nil when the photo has no clear subject
    static func detect(in source: ManagedImage) -> Alpha? {
        let small = source.resized(maxDim: 1800) ?? source
        guard let cg = small.toCGImage() else { return nil }
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        guard (try? handler.perform([request])) != nil,
              let found = request.results?.first,
              let pb = try? found.generateScaledMaskForImage(forInstances: found.allInstances, from: handler) else { return nil }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        let stride = CVPixelBufferGetBytesPerRow(pb)
        guard w > 0, h > 0, let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let isFloat = CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_OneComponent32Float
        var bytes = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            let row = base.advanced(by: y * stride)
            if isFloat {
                let src = row.assumingMemoryBound(to: Float.self)
                for x in 0..<w { bytes[y * w + x] = UInt8(max(0, min(255, src[x] * 255 + 0.5))) }
            } else {
                let src = row.assumingMemoryBound(to: UInt8.self)
                for x in 0..<w { bytes[y * w + x] = src[x] }
            }
        }
        return Alpha(bytes: bytes, width: w, height: h)
    }

    /// Without a subject the mask selects nothing, rather than a made-up shape
    static func store(_ alpha: Alpha?, for maskID: UInt32) {
        let a = alpha ?? Alpha(bytes: [0], width: 1, height: 1)
        a.bytes.withUnsafeBufferPointer {
            pc_mask_set_ai_alpha(maskID, $0.baseAddress, Int32(a.width), Int32(a.height))
        }
    }
}
