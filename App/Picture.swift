import CoreVideo
import FastLink
import Metal
import QuartzCore
import RFB
import UIKit
import VideoToolbox

/// The Mac's picture, drawn with Metal, whether it arrives by Screen Sharing or as the helper's video.
/// Screen Sharing copies only changed areas. Nothing is drawn unless something changed.
final class PictureView: UIView {
    /// Filled by the decoder, emptied by the display link.
    final class Source: @unchecked Sendable {
        private let lock = NSLock()
        private var buffer: Framebuffer?
        private var changed: [PixelRect] = []
        private var signalled = false
        private var video: CVPixelBuffer?
        private var queued = FrameQueue<(frame: CVPixelBuffer, arrived: Double)>()
        private var arrived: Double?
        private var delays = LatencyStats(), timing = FrameTiming()
        /// Holds a frame back for one refresh when they arrive bunched.
        var smooths: Bool { get { lock.withLock { queued.limit > 1 } } set { lock.withLock { queued.limit = newValue ? 2 : 1 } } }
        var wake: (@Sendable () -> Void)?

        func set(_ next: Framebuffer) { lock.withLock { buffer = next; changed = []; video = nil; queued.clear() } }

        /// Unless smoothing, the newest video frame replaces any not yet drawn.
        func show(_ frame: CVPixelBuffer, arrived when: Double) {
            let wake = lock.withLock {
                queued.push((frame, when))
                if video == nil { video = frame }
                buffer = nil
                defer { signalled = true }
                return signalled ? nil : self.wake
            }
            wake?()
        }
        var videoFrame: CVPixelBuffer? { lock.withLock { video } }
        /// True while frames are still waiting their turn.
        var hasMore: Bool { lock.withLock { !queued.isEmpty } }
        /// When the frame about to be drawn arrived, once: drawing it again is not timed.
        func takeArrival() -> Double? { lock.withLock { defer { arrived = nil }; return arrived } }
        func presented(arrived: Double, at time: Double) { lock.withLock { delays.add((time - arrived) * 1000); timing.shown(at: time) } }
        /// What reached the screen since the last call. `delay` is milliseconds from arrival, nil when nothing did.
        func takeStats() -> (delay: Double?, shown: Int, skipped: Int, stutters: Int) {
            lock.withLock {
                let paced = timing.take()
                defer { delays.reset(); queued.resetSkipped() }
                return (delays.count > 0 ? delays.percentile(0.5) : nil, paced.shown, queued.skipped, paced.stutters)
            }
        }

        func update(_ rects: [PixelRect]) {
            let wake = lock.withLock {
                changed += rects
                if changed.count > 64 { changed = [changed.dropFirst().reduce(changed[0]) { $0.union($1) }] }
                defer { signalled = true }
                return signalled ? nil : self.wake
            }
            wake?()
        }

        /// The next frame to draw, or the last one again when none is waiting.
        func take() -> (Framebuffer?, [PixelRect], CVPixelBuffer?) {
            lock.withLock {
                if let next = queued.pop() { video = next.frame; arrived = next.arrived }
                defer { changed = []; signalled = !queued.isEmpty }
                return (buffer, changed, video)
            }
        }
        var framebuffer: Framebuffer? { lock.withLock { buffer } }
    }

    let source = Source()
    var viewport = Viewport() { didSet { if viewport != oldValue { draw() } } }

    override class var layerClass: AnyClass { CAMetalLayer.self }
    private var metal: CAMetalLayer { layer as! CAMetalLayer }
    private let device: any MTLDevice, queue: any MTLCommandQueue, pipeline: any MTLRenderPipelineState, highRangePipeline: any MTLRenderPipelineState
    private var copied: (any MTLTexture)?
    private weak var textureOwner: Framebuffer?
    private var link: CADisplayLink?
    private var videoTextures: CVMetalTextureCache?
    private var shownSpace: CGColorSpace?
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!, displayP3 = CGColorSpace(name: CGColorSpace.displayP3)!,
                       highRange = CGColorSpace(name: CGColorSpace.itur_2100_PQ)!
    /// Video frames put on the screen, for tests.
    private(set) var videoDraws = 0

    // Four samples a pixel keep small text readable when a large Mac screen is shown smaller than life.
    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct Corner { float4 position [[position]]; float2 uv; };
    vertex Corner corner(uint i [[vertex_id]], constant float4 &r [[buffer(0)]]) {
        float2 uv = float2(i & 1, i >> 1);
        return { float4(r.xy + uv * r.zw, 0, 1), uv };
    }
    fragment float4 colour(Corner in [[stage_in]], texture2d<float> t [[texture(0)]]) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        // At life size or larger one sample is sharpest. Four of them would blur each pixel into its neighbours.
        float2 texels = fwidth(in.uv) * float2(t.get_width(), t.get_height());
        if (max(texels.x, texels.y) <= 1.05) return float4(t.sample(s, in.uv).rgb, 1);
        float2 dx = dfdx(in.uv) * 0.25, dy = dfdy(in.uv) * 0.25;
        float3 c = t.sample(s, in.uv + dx + dy).rgb + t.sample(s, in.uv + dx - dy).rgb
                 + t.sample(s, in.uv - dx + dy).rgb + t.sample(s, in.uv - dx - dy).rgb;
        return float4(c * 0.25, 1);
    }
    """

    /// `nil` only where Metal is missing, which no supported device is.
    static func make() -> PictureView? {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: shader, options: nil) else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "corner")
        descriptor.fragmentFunction = library.makeFunction(name: "colour")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }
        descriptor.colorAttachments[0].pixelFormat = .bgr10a2Unorm
        guard let highRangePipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }
        return PictureView(device, queue, pipeline, highRangePipeline)
    }

    private init(_ device: any MTLDevice, _ queue: any MTLCommandQueue, _ pipeline: any MTLRenderPipelineState, _ highRangePipeline: any MTLRenderPipelineState) {
        self.device = device; self.queue = queue; self.pipeline = pipeline; self.highRangePipeline = highRangePipeline
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        metal.device = device
        metal.pixelFormat = .bgra8Unorm
        metal.colorspace = Self.sRGB
        CVMetalTextureCacheCreate(nil, nil, device, nil, &videoTextures)
        metal.isOpaque = true
        source.wake = { [weak self] in DispatchQueue.main.async { self?.draw() } }
    }
    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        link?.invalidate()
        link = nil
        guard let window else { return }
        #if os(visionOS)
        let link: CADisplayLink? = CADisplayLink(target: self, selector: #selector(tick))
        let fastest: Float = 90
        #else
        let link = window.screen.displayLink(withTarget: self, selector: #selector(tick))
        let fastest = Float(window.screen.maximumFramesPerSecond)
        #endif
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: fastest, preferred: fastest)
        link?.add(to: .main, forMode: .common)
        self.link = link
        draw()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        #if os(visionOS)
        let scale: CGFloat = 2
        #else
        let scale = window?.screen.nativeScale ?? 2
        #endif
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        if metal.drawableSize != size { metal.contentsScale = scale; metal.drawableSize = size; if let videoTextures { CVMetalTextureCacheFlush(videoTextures, 0) } }
        draw()
    }

    private func draw() { link?.isPaused = false }

    @objc private func tick() {
        link?.isPaused = true                             // until something changes again
        let (buffer, changed, video) = source.take()
        guard bounds.width > 0 else { return }
        if let video { draw(video) } else if let buffer { draw(buffer, changed) }
        if source.hasMore { draw() }                      // one each refresh
    }

    private func draw(_ frame: CVPixelBuffer) {
        guard let videoTextures else { return }
        var made: CVMetalTexture?
        let isHigh = CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_ARGB2101010LEPacked
        CVMetalTextureCacheCreateTextureFromImage(nil, videoTextures, frame, nil, isHigh ? .bgr10a2Unorm : .bgra8Unorm, CVPixelBufferGetWidth(frame), CVPixelBufferGetHeight(frame), 0, &made)
        guard let made, let texture = CVMetalTextureGetTexture(made) else { return }
        // The helper sends the Mac's wider colours, and says so in the video.
        let primaries = CVBufferCopyAttachment(frame, kCVImageBufferColorPrimariesKey, nil) as? String
        show(isHigh ? Self.highRange : primaries == kCVImageBufferColorPrimaries_P3_D65 as String ? Self.displayP3 : Self.sRGB)
        copied = nil                                    // Screen Sharing starts afresh if it takes over
        textureOwner = nil
        // The frame's memory must not be reused until it has been drawn.
        if render(texture, keeping: made) { videoDraws += 1 }
    }

    private func show(_ space: CGColorSpace) {
        guard shownSpace !== space else { return }
        shownSpace = space
        let high = space === Self.highRange
        metal.pixelFormat = high ? .bgr10a2Unorm : .bgra8Unorm
        metal.wantsExtendedDynamicRangeContent = high
        metal.colorspace = space
    }

    private func draw(_ buffer: Framebuffer, _ changed: [PixelRect]) {
        show(Self.sRGB)
        var areas = changed
        if textureOwner !== buffer {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: buffer.width, height: buffer.height, mipmapped: false)
            d.storageMode = .shared
            copied = device.makeTexture(descriptor: d)
            textureOwner = buffer
            areas = [PixelRect(x: 0, y: 0, width: buffer.width, height: buffer.height)]
        }
        guard let texture = copied else { return }
        buffer.withPixels { base in
            // An area can belong to an earlier, larger screen when the connection has just been replaced.
            for r in areas where r.width > 0 && r.height > 0 && r.x + r.width <= buffer.width && r.y + r.height <= buffer.height {
                texture.replace(region: MTLRegionMake2D(r.x, r.y, r.width, r.height), mipmapLevel: 0, withBytes: base + r.y * buffer.width + r.x, bytesPerRow: buffer.width * 4)
            }
        }
        _ = render(texture)
    }

    private func render(_ texture: any MTLTexture, keeping: CVMetalTexture? = nil) -> Bool {
        guard let drawable = metal.nextDrawable(), let commands = queue.makeCommandBuffer() else { draw(); return false }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0.055, green: 0.06, blue: 0.075, alpha: 1)
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return false }
        let r = viewport.rect
        var corners = SIMD4<Float>(Float(r.minX / bounds.width * 2 - 1), Float(1 - r.minY / bounds.height * 2),
                                   Float(r.width / bounds.width * 2), Float(-r.height / bounds.height * 2))
        encoder.setRenderPipelineState(metal.pixelFormat == .bgr10a2Unorm ? highRangePipeline : pipeline)
        encoder.setVertexBytes(&corners, length: 16, index: 0)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        if keeping != nil, let arrived = source.takeArrival() {
            let source = source
            #if targetEnvironment(simulator)
            source.presented(arrived: arrived, at: CACurrentMediaTime())        // it cannot say when a frame was shown
            #else
            drawable.addPresentedHandler { if $0.presentedTime > 0 { source.presented(arrived: arrived, at: $0.presentedTime) } }
            #endif
        }
        commands.present(drawable)
        nonisolated(unsafe) let held = keeping
        commands.addCompletedHandler { _ in _ = held }
        commands.commit()
        return true
    }

    /// A small copy for the computer's card.
    func snapshot() -> UIImage? {
        if let frame = source.videoFrame {
            var image: CGImage?
            VTCreateCGImageFromCVPixelBuffer(frame, options: nil, imageOut: &image)
            return image.flatMap { UIImage(cgImage: $0).smaller }
        }
        guard let buffer = source.framebuffer else { return nil }
        let whole: CGImage? = buffer.withPixels { base in
            CGContext(data: base, width: buffer.width, height: buffer.height, bitsPerComponent: 8, bytesPerRow: buffer.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)?.makeImage()
        }
        return whole.flatMap { UIImage(cgImage: $0).smaller }
    }
}

extension UIImage {
    var smaller: UIImage? {
        let width: CGFloat = 900
        return preparingThumbnail(of: CGSize(width: width, height: width * size.height / max(size.width, 1)))
    }
}
