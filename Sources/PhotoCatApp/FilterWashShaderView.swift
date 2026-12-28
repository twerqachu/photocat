import AppKit
import Metal
import MetalKit
import QuartzCore
import SwiftUI

struct FilterWashTransition: Equatable {
    let id: UInt64
    let fromImage: CGImage
    let toImage: CGImage
    let direction: Float
    let seed: Float

    static func == (lhs: FilterWashTransition, rhs: FilterWashTransition) -> Bool {
        lhs.id == rhs.id
    }
}

private struct WashUniforms {
    var progress: Float
    var direction: Float
    var seed: Float
    var aspect: Float
}

final class FilterWashMetalEngine {
    static let shared = FilterWashMetalEngine()

    let device: MTLDevice?
    let commandQueue: MTLCommandQueue?
    let pipelineState: MTLRenderPipelineState?
    let samplerState: MTLSamplerState?

    var isAvailable: Bool { pipelineState != nil }

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct WashUniforms {
        float progress;
        float direction;
        float seed;
        float aspect;
    };

    struct VertexOut {
        float4 pos [[position]];
        float2 uv;
    };

    static inline float hash12(float2 p) {
        float3 p3 = fract(float3(p.xyx) * 0.1031);
        p3 += dot(p3, p3.yzx + 33.33);
        return fract((p3.x + p3.y) * p3.z);
    }

    static inline float valueNoise(float2 p) {
        float2 i = floor(p);
        float2 f = fract(p);
        float2 u = f * f * (3.0 - 2.0 * f);
        float a = hash12(i + float2(0.0, 0.0));
        float b = hash12(i + float2(1.0, 0.0));
        float c = hash12(i + float2(0.0, 1.0));
        float d = hash12(i + float2(1.0, 1.0));
        return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
    }

    static inline float fbm2(float2 p) {
        float v = 0.62 * valueNoise(p);
        v += 0.38 * valueNoise(p * 2.07 + float2(5.2, 1.3));
        return v;
    }

    vertex VertexOut washVertex(uint vid [[vertex_id]]) {
        constexpr float2 positions[3] = {
            float2(-1.0, -1.0),
            float2( 3.0, -1.0),
            float2(-1.0,  3.0)
        };
        constexpr float2 uvs[3] = {
            float2(0.0, 1.0),
            float2(2.0, 1.0),
            float2(0.0, -1.0)
        };
        VertexOut out;
        out.pos = float4(positions[vid], 0.0, 1.0);
        out.uv = uvs[vid];
        return out;
    }

    fragment float4 washFragment(
        VertexOut in [[stage_in]],
        texture2d<float> fromTex [[texture(0)]],
        texture2d<float> toTex [[texture(1)]],
        sampler texSampler [[sampler(0)]],
        constant WashUniforms& u [[buffer(0)]]
    ) {
        float2 uv = in.uv;
        float4 oldCol = fromTex.sample(texSampler, uv);
        float4 newCol = toTex.sample(texSampler, uv);

        if (u.progress <= 0.0001) {
            return float4(oldCol.rgb, 1.0);
        }
        if (u.progress >= 0.9999) {
            return float4(newCol.rgb, 1.0);
        }

        float p = 1.0 - pow(1.0 - clamp(u.progress, 0.0, 1.0), 2.6);
        float sweep = (u.direction >= 0.0)
            ? (uv.x * 0.68 + (1.0 - uv.y) * 0.32)
            : ((1.0 - uv.x) * 0.68 + uv.y * 0.32);

        float luma = dot(newCol.rgb, float3(0.2126, 0.7152, 0.0722));
        float delta = length(newCol.rgb - oldCol.rgb);
        float flow = fbm2(uv * float2(7.0 * u.aspect, 7.0) + u.seed * 13.7);

        float pxFine = hash12(floor(in.pos.xy) + u.seed * 997.0);
        float pxCell = hash12(floor(in.pos.xy * 0.5) + u.seed * 313.0);
        float pxHash = mix(pxFine, pxCell, 0.35);

        float threshold = clamp(sweep * 0.66 + flow * 0.22 + (1.0 - luma) * 0.12, 0.0, 1.0);
        float front = mix(-0.15, 1.15, p);
        float dist = front - threshold;

        float reveal = smoothstep(-0.045, 0.045, dist + (pxHash - 0.5) * 0.08);

        float edgeMask = exp(-pow(dist / 0.040, 2.0)) * sin(clamp(p, 0.0, 1.0) * 3.14159265);
        float deltaWeight = 0.30 + 0.70 * clamp(delta * 2.4, 0.0, 1.0);
        float3 tint = mix(float3(1.0, 0.86, 0.56), float3(0.72, 0.90, 1.0), pxHash);
        float glint = edgeMask * (0.06 + 0.18 * pow(pxHash, 4.0)) * deltaWeight;

        float3 rgb = mix(oldCol.rgb, newCol.rgb, reveal);
        rgb += tint * glint * (1.0 - rgb * 0.55);
        return float4(saturate(rgb), 1.0);
    }
    """

    private init() {
        guard let dev = MTLCreateSystemDefaultDevice(),
              let queue = dev.makeCommandQueue() else {
            self.device = nil
            self.commandQueue = nil
            self.pipelineState = nil
            self.samplerState = nil
            return
        }

        let library: MTLLibrary
        do {
            library = try dev.makeLibrary(source: Self.shaderSource, options: nil)
        } catch {
            NSLog("FilterWashMetalEngine shader compile failed: \(error)")
            self.device = dev
            self.commandQueue = queue
            self.pipelineState = nil
            self.samplerState = nil
            return
        }

        guard let vert = library.makeFunction(name: "washVertex"),
              let frag = library.makeFunction(name: "washFragment") else {
            self.device = dev
            self.commandQueue = queue
            self.pipelineState = nil
            self.samplerState = nil
            return
        }

        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vert
        desc.fragmentFunction = frag
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm

        let pipeline = try? dev.makeRenderPipelineState(descriptor: desc)

        let sampDesc = MTLSamplerDescriptor()
        sampDesc.minFilter = .linear
        sampDesc.magFilter = .linear
        sampDesc.sAddressMode = .clampToEdge
        sampDesc.tAddressMode = .clampToEdge
        let sampler = dev.makeSamplerState(descriptor: sampDesc)

        self.device = dev
        self.commandQueue = queue
        self.pipelineState = pipeline
        self.samplerState = sampler
    }

    func makeTexture(from cgImage: CGImage) -> MTLTexture? {
        guard let device else { return nil }
        let w = cgImage.width
        let h = cgImage.height
        guard w > 0, h > 0 else { return nil }

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: w,
            height: h,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        guard let texture = device.makeTexture(descriptor: desc) else { return nil }

        let region = MTLRegionMake2D(0, 0, w, h)
        let byteOrder = cgImage.bitmapInfo.intersection(.byteOrderMask)
        let alpha = cgImage.alphaInfo
        let isFastRGBA8 = cgImage.bitsPerComponent == 8
            && cgImage.bitsPerPixel == 32
            && byteOrder == []
            && (alpha == .noneSkipLast || alpha == .premultipliedLast || alpha == .last)

        if isFastRGBA8,
           let providerData = cgImage.dataProvider?.data,
           let ptr = CFDataGetBytePtr(providerData) {
            let bpr = cgImage.bytesPerRow
            if CFDataGetLength(providerData) >= bpr * h {
                texture.replace(region: region, mipmapLevel: 0, withBytes: ptr, bytesPerRow: bpr)
                return texture
            }
        }

        // Fallback: render into tightly packed sRGB RGBA8 buffer
        let bpr = w * 4
        var buffer = [UInt8](repeating: 0, count: bpr * h)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue
        let drawn = buffer.withUnsafeMutableBytes { rawBuf -> Bool in
            guard let base = rawBuf.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: w,
                    height: h,
                    bitsPerComponent: 8,
                    bytesPerRow: bpr,
                    space: cs,
                    bitmapInfo: bitmapInfo
                  ) else {
                return false
            }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        buffer.withUnsafeBytes { rawBuf in
            if let base = rawBuf.baseAddress {
                texture.replace(region: region, mipmapLevel: 0, withBytes: base, bytesPerRow: bpr)
            }
        }
        return texture
    }
}

final class FilterWashMTKView: MTKView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

struct FilterWashOverlayView: NSViewRepresentable {
    let transition: FilterWashTransition
    let onComplete: (UInt64) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onComplete: onComplete)
    }

    func makeNSView(context: Context) -> FilterWashMTKView {
        let view = FilterWashMTKView(frame: .zero, device: FilterWashMetalEngine.shared.device)
        view.colorPixelFormat = .bgra8Unorm
        view.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        view.framebufferOnly = true
        view.preferredFramesPerSecond = 120
        view.enableSetNeedsDisplay = false
        view.clearColor = MTLClearColorMake(0, 0, 0, 1)
        view.wantsLayer = true
        view.layer?.isOpaque = true
        view.isPaused = true
        view.delegate = context.coordinator
        context.coordinator.configure(transition: transition, view: view)
        return view
    }

    func updateNSView(_ nsView: FilterWashMTKView, context: Context) {
        context.coordinator.onComplete = onComplete
        if context.coordinator.currentID != transition.id {
            context.coordinator.configure(transition: transition, view: nsView)
        }
    }

    static func dismantleNSView(_ nsView: FilterWashMTKView, coordinator: Coordinator) {
        nsView.isPaused = true
        nsView.delegate = nil
    }

    final class Coordinator: NSObject, MTKViewDelegate {
        var onComplete: (UInt64) -> Void
        var currentID: UInt64 = 0

        private var fromTexture: MTLTexture?
        private var toTexture: MTLTexture?
        private var direction: Float = 1.0
        private var seed: Float = 0.0
        private var aspect: Float = 1.5
        private var startTime: CFTimeInterval = 0
        private var completed = true
        private let duration: CFTimeInterval = 0.28

        init(onComplete: @escaping (UInt64) -> Void) {
            self.onComplete = onComplete
        }

        func configure(transition: FilterWashTransition, view: MTKView) {
            let engine = FilterWashMetalEngine.shared
            guard engine.isAvailable,
                  let fromTex = engine.makeTexture(from: transition.fromImage),
                  let toTex = engine.makeTexture(from: transition.toImage) else {
                currentID = transition.id
                completed = true
                view.isPaused = true
                let finishedID = transition.id
                DispatchQueue.main.async { [weak self] in
                    self?.onComplete(finishedID)
                }
                return
            }

            currentID = transition.id
            fromTexture = fromTex
            toTexture = toTex
            direction = transition.direction
            seed = transition.seed
            aspect = Float(transition.toImage.width) / Float(max(1, transition.toImage.height))
            startTime = CACurrentMediaTime()
            completed = false
            view.isPaused = false
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            guard !completed,
                  let fromTexture,
                  let toTexture,
                  let pipeline = FilterWashMetalEngine.shared.pipelineState,
                  let sampler = FilterWashMetalEngine.shared.samplerState,
                  let queue = FilterWashMetalEngine.shared.commandQueue,
                  let rpd = view.currentRenderPassDescriptor,
                  let drawable = view.currentDrawable,
                  let cmdBuf = queue.makeCommandBuffer(),
                  let encoder = cmdBuf.makeRenderCommandEncoder(descriptor: rpd) else {
                return
            }

            let elapsed = CACurrentMediaTime() - startTime
            let progress = min(max(Float(elapsed / duration), 0.0), 1.0)
            var uniforms = WashUniforms(
                progress: progress,
                direction: direction,
                seed: seed,
                aspect: aspect
            )

            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentTexture(fromTexture, index: 0)
            encoder.setFragmentTexture(toTexture, index: 1)
            encoder.setFragmentSamplerState(sampler, index: 0)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<WashUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()

            cmdBuf.present(drawable)
            cmdBuf.commit()

            if elapsed >= duration {
                completed = true
                view.isPaused = true
                let finishedID = currentID
                DispatchQueue.main.async { [weak self] in
                    self?.onComplete(finishedID)
                }
            }
        }
    }
}
