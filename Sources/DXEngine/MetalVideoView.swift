import AppKit
import Metal
import QuartzCore
import CoreVideo
import simd
import DXCore

private let shaderSource = """
#include <metal_stdlib>
using namespace metal;
struct U { float3x3 m; float3 offset; float2 video; float2 target; float2 chromaShift; int filter; };
struct V { float4 pos [[position]]; float2 uv; };
vertex V vs(uint i [[vertex_id]], constant float4 &rect [[buffer(0)]]) {
    float2 p = float2(i & 1, i >> 1);
    V o; o.pos = float4(mix(rect.xy, rect.zw, p), 0, 1); o.uv = float2(p.x, p.y); return o;
}
constexpr sampler lin(filter::linear, address::clamp_to_edge);
constexpr sampler near(filter::nearest, address::clamp_to_edge);
static float sinc1(float x) { x = abs(x) < 1e-4 ? 1e-4 : x; float a = M_PI_F * x; return sin(a) / a; }
static float lanczos3(float x) { x = abs(x); return x >= 3 ? 0 : sinc1(x) * sinc1(x / 3); }
// Catmull-Rom with 9 bilinear fetches
static float4 bicubic(texture2d<float> t, float2 uv, float2 size) {
    float2 p = uv * size, c = floor(p - 0.5) + 0.5, f = p - c;
    float2 w0 = f * (-0.5 + f * (1.0 - 0.5 * f)), w1 = 1.0 + f * f * (-2.5 + 1.5 * f);
    float2 w2 = f * (0.5 + f * (2.0 - 1.5 * f)), w3 = f * f * (-0.5 + 0.5 * f);
    float2 w12 = w1 + w2, t0 = (c - 1) / size, t3 = (c + 2) / size, t12 = (c + w2 / w12) / size;
    return t.sample(lin, float2(t0.x, t0.y)) * w0.x * w0.y + t.sample(lin, float2(t12.x, t0.y)) * w12.x * w0.y + t.sample(lin, float2(t3.x, t0.y)) * w3.x * w0.y
         + t.sample(lin, float2(t0.x, t12.y)) * w0.x * w12.y + t.sample(lin, float2(t12.x, t12.y)) * w12.x * w12.y + t.sample(lin, float2(t3.x, t12.y)) * w3.x * w12.y
         + t.sample(lin, float2(t0.x, t3.y)) * w0.x * w3.y + t.sample(lin, float2(t12.x, t3.y)) * w12.x * w3.y + t.sample(lin, float2(t3.x, t3.y)) * w3.x * w3.y;
}
// Lanczos-3; when minifying, the kernel is widened so that no source pixel is skipped
static float4 lanczos(texture2d<float> t, float2 uv, float2 size, float2 ratio) {
    float2 s = max(float2(1), ratio), p = uv * size - 0.5;
    int2 r = int2(min(ceil(3.0 * s), float2(9))), b = int2(floor(p));
    float4 sum = 0; float total = 0;
    for (int y = -r.y + 1; y <= r.y; y++) {
        float wy = lanczos3((float(b.y + y) - p.y) / s.y);
        for (int x = -r.x + 1; x <= r.x; x++) {
            float w = wy * lanczos3((float(b.x + x) - p.x) / s.x);
            sum += w * t.read(uint2(clamp(b + int2(x, y), int2(0), int2(size) - 1))); total += w;
        }
    }
    return sum / total;
}
static float4 sampleTex(texture2d<float> t, float2 uv, int filter, float2 ratio) {
    float2 size = float2(t.get_width(), t.get_height());
    switch (filter) {
        case 0: return t.sample(near, uv);
        case 2: return bicubic(t, uv, size);
        case 3: return lanczos(t, uv, size, ratio);
        default: return t.sample(lin, uv);
    }
}
fragment float4 fs(V in [[stage_in]], texture2d<float> y [[texture(0)]], texture2d<float> c [[texture(1)]], constant U &u [[buffer(0)]]) {
    float2 ratio = u.video / u.target;
    float l = sampleTex(y, in.uv, u.filter, ratio).r;
    float2 cuv = in.uv + u.chromaShift;
    // The chroma plane is always reconstructed smoothly, even at 1:1
    float2 cc = (u.filter == 3 ? sampleTex(c, cuv, 3, ratio * 0.5) : u.filter == 1 ? c.sample(lin, cuv) : bicubic(c, cuv, float2(c.get_width(), c.get_height()))).rg;
    return float4(saturate(u.m * (float3(l, cc) - u.offset)), 1);
}
"""

private struct Uniforms {
    var m: simd_float3x3
    var offset: simd_float3
    var video: simd_float2
    var target: simd_float2
    var chromaShift: simd_float2
    var filter: Int32
}

/// Colour conversion derived from the tags of the decoded buffer.
public enum ColorConversion {
    public struct Parameters: Equatable { public var kr: Double, kb: Double, fullRange: Bool, bits: Int }
    public static func parameters(_ b: CVPixelBuffer) -> Parameters {
        let matrix = CVBufferCopyAttachment(b, kCVImageBufferYCbCrMatrixKey, nil) as? String
        let f = CVPixelBufferGetPixelFormatType(b)
        let full = f == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange || f == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        let ten = f == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange || f == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        var k = (0.2126, 0.0722)
        if matrix == kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String { k = (0.299, 0.114) }
        if matrix == kCVImageBufferYCbCrMatrix_ITU_R_2020 as String { k = (0.2627, 0.0593) }
        return Parameters(kr: k.0, kb: k.1, fullRange: full, bits: ten ? 10 : 8)
    }
    /// Row-major RGB = M · (YCbCr − offset) for normalized texture samples.
    public static func matrix(_ p: Parameters) -> (m: [[Double]], offset: [Double]) {
        let kg = 1 - p.kr - p.kb
        // 10-bit samples are stored in the high bits of 16: normalized value = code·64 / 65535
        let maxCode = p.bits == 10 ? 65535.0 / 64 : 255.0
        let s = p.bits == 10 ? 4.0 : 1.0
        let yOff = p.fullRange ? 0 : 16 * s / maxCode, cOff = 128 * s / maxCode
        let yScale = p.fullRange ? maxCode / (p.bits == 10 ? 1023 : 255) : maxCode / (219 * s)
        let cScale = p.fullRange ? maxCode / (p.bits == 10 ? 1023 : 255) : maxCode / (224 * s)
        let m = [[yScale, 0, 2 * (1 - p.kr) * cScale],
                 [yScale, -2 * (1 - p.kb) * p.kb / kg * cScale, -2 * (1 - p.kr) * p.kr / kg * cScale],
                 [yScale, 2 * (1 - p.kb) * cScale, 0]]
        return (m, [yOff, cOff, cOff])
    }
}

/// Zero-copy rendering: IOSurface-backed decoder output → Metal texture → drawable.
public final class VideoRenderer {
    public let layer = CAMetalLayer()
    public let mailbox: FrameMailbox
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private var cache: CVMetalTextureCache?
    private let stats: SessionStats
    private let lock = NSLock()
    private var viewSize = PixelSize(0, 0)
    private var filter: ScalingFilter = .automatic
    private var running = true
    private var lastFrame: DecodedFrame?
    private var lastRepresent = false
    public private(set) var videoSize = PixelSize(0, 0)
    public var onVideoSize: ((PixelSize) -> Void)?
    public var onFirstFrame: (() -> Void)?
    private var first = true

    public init(stats: SessionStats, vsync: Bool) throws {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue() else { throw DXError.unsupported("Metal is not available") }
        device = d; queue = q; self.stats = stats
        mailbox = FrameMailbox(stats: stats)
        layer.device = d
        layer.pixelFormat = .bgr10a2Unorm
        layer.framebufferOnly = true
        layer.isOpaque = true
        layer.maximumDrawableCount = vsync ? 3 : 2
        layer.displaySyncEnabled = vsync
        layer.allowsNextDrawableTimeout = true
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.backgroundColor = CGColor(gray: 0, alpha: 1)
        // Never let Core Animation stretch an outdated drawable
        layer.contentsGravity = .center
        layer.magnificationFilter = .nearest
        let lib = try d.makeLibrary(source: shaderSource, options: nil)
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = lib.makeFunction(name: "vs")
        desc.fragmentFunction = lib.makeFunction(name: "fs")
        desc.colorAttachments[0].pixelFormat = layer.pixelFormat
        pipeline = try d.makeRenderPipelineState(descriptor: desc)
        CVMetalTextureCacheCreate(nil, nil, d, nil, &cache)
        let t = Thread { [weak self] in self?.loop() }
        t.name = "render"; t.qualityOfService = .userInteractive
        t.start()
    }

    public func stop() { lock.lock(); running = false; lock.unlock(); mailbox.signal.signal() }
    public func set(filter f: ScalingFilter) { lock.lock(); filter = f; lock.unlock(); redraw() }
    public func set(vsync: Bool) { layer.displaySyncEnabled = vsync }

    public func resize(_ size: PixelSize, scale: CGFloat) {
        lock.lock(); viewSize = size; lock.unlock()
        layer.contentsScale = scale
        layer.drawableSize = CGSize(width: size.width, height: size.height)
        redraw()
    }
    private func redraw() { lock.lock(); lastRepresent = true; lock.unlock(); mailbox.signal.signal() }

    private func loop() {
        while true {
            mailbox.signal.wait()
            lock.lock(); let run = running, again = lastRepresent; lastRepresent = false; lock.unlock()
            if !run { return }
            autoreleasepool {
                if let f = mailbox.take() { draw(f, measure: true) }
                else if again, let f = lastFrame { draw(f, measure: false) }
            }
        }
    }

    /// The most recent frame (for screenshots).
    public func currentBuffer() -> CVPixelBuffer? { lock.lock(); defer { lock.unlock() }; return lastFrame?.buffer }

    private func texture(_ b: CVPixelBuffer, _ plane: Int, _ format: MTLPixelFormat) -> (MTLTexture, CVMetalTexture)? {
        guard let cache else { return nil }
        var t: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, cache, b, nil, format, CVPixelBufferGetWidthOfPlane(b, plane), CVPixelBufferGetHeightOfPlane(b, plane), plane, &t)
        guard let t, let m = CVMetalTextureGetTexture(t) else { return nil }
        return (m, t)
    }

    static func resolve(_ f: ScalingFilter, video: PixelSize, w: Double, h: Double) -> Int32 {
        if Int(w) == video.width && Int(h) == video.height { return 0 } // 1:1: pixel-perfect, no resampling
        switch f {
        case .nearest: return 0
        case .bilinear: return 1
        case .bicubic: return 2
        case .lanczos: return 3
        case .automatic: return w < Double(video.width) ? 3 : 2
        }
    }

    private func draw(_ f: DecodedFrame, measure: Bool) {
        let size = PixelSize(CVPixelBufferGetWidth(f.buffer), CVPixelBufferGetHeight(f.buffer))
        lock.lock()
        lastFrame = f
        let view = viewSize, fl = filter
        let changed = size != videoSize
        videoSize = size
        lock.unlock()
        if changed { onVideoSize?(size) }
        if first { first = false; onFirstFrame?() }
        guard view.width > 0, let drawable = layer.nextDrawable(), let cb = queue.makeCommandBuffer() else { return }
        let target = PixelSize(drawable.texture.width, drawable.texture.height)
        let r = DisplayMath.aspectFit(video: size, view: target)
        let p = ColorConversion.parameters(f.buffer), c = ColorConversion.matrix(p)
        let ten = p.bits == 10
        guard let (y, yr) = texture(f.buffer, 0, ten ? .r16Unorm : .r8Unorm), let (uv, uvr) = texture(f.buffer, 1, ten ? .rg16Unorm : .rg8Unorm) else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.colorAttachments[0].storeAction = .store
        guard let e = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
        let W = Double(target.width), H = Double(target.height)
        var rect = simd_float4(Float(r.x / W * 2 - 1), Float(1 - r.y / H * 2), Float((r.x + r.w) / W * 2 - 1), Float(1 - (r.y + r.h) / H * 2))
        let col = { (j: Int) in simd_float3(Float(c.m[0][j]), Float(c.m[1][j]), Float(c.m[2][j])) }
        // Left-cosited chroma (MPEG-2/H.26x default): shift by a quarter of a chroma texel
        let loc = CVBufferCopyAttachment(f.buffer, kCVImageBufferChromaLocationTopFieldKey, nil) as? String
        let left = loc == nil || loc == kCVImageBufferChromaLocation_Left as String || loc == kCVImageBufferChromaLocation_TopLeft as String
        let top = loc == kCVImageBufferChromaLocation_TopLeft as String || loc == kCVImageBufferChromaLocation_Top as String
        var u = Uniforms(m: simd_float3x3(col(0), col(1), col(2)), offset: simd_float3(Float(c.offset[0]), Float(c.offset[1]), Float(c.offset[2])),
                         video: simd_float2(Float(size.width), Float(size.height)), target: simd_float2(Float(r.w), Float(r.h)),
                         chromaShift: simd_float2(left ? 0.5 / Float(size.width) : 0, top ? 0.5 / Float(size.height) : 0),
                         filter: Self.resolve(fl, video: size, w: r.w, h: r.h))
        e.setRenderPipelineState(pipeline)
        e.setVertexBytes(&rect, length: 16, index: 0)
        e.setFragmentTexture(y, index: 0)
        e.setFragmentTexture(uv, index: 1)
        e.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        e.endEncoding()
        if measure {
            let stats = self.stats
            var t = f.timing
            drawable.addPresentedHandler { d in
                guard d.presentedTime > 0 else { return }
                t.presented = d.presentedTime * 1_000_000
                stats.presented(t)
            }
        }
        // Keep the textures (and the decoder surface) alive until the GPU is done
        cb.addCompletedHandler { _ in _ = (yr, uvr, f.buffer) }
        cb.present(drawable)
        cb.commit()
    }
}
