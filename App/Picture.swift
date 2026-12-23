import Metal
import QuartzCore
import RFB
import UIKit

/// The Screen Sharing picture, drawn with Metal. Only changed areas are copied, and only when something changed.
final class PictureView: UIView {
    /// Filled by the decoder, emptied by the display link.
    final class Source: @unchecked Sendable {
        private let lock = NSLock()
        private var buffer: Framebuffer?
        private var changed: [PixelRect] = []
        private var signalled = false
        var wake: (@Sendable () -> Void)?

        func set(_ next: Framebuffer) { lock.withLock { buffer = next; changed = [] } }

        func update(_ rects: [PixelRect]) {
            let wake = lock.withLock {
                changed += rects
                if changed.count > 64 { changed = [changed.dropFirst().reduce(changed[0]) { $0.union($1) }] }
                defer { signalled = true }
                return signalled ? nil : self.wake
            }
            wake?()
        }

        func take() -> (Framebuffer?, [PixelRect]) { lock.withLock { defer { changed = []; signalled = false }; return (buffer, changed) } }
        var framebuffer: Framebuffer? { lock.withLock { buffer } }
    }

    let source = Source()
    var viewport = Viewport() { didSet { if viewport != oldValue { draw() } } }

    override class var layerClass: AnyClass { CAMetalLayer.self }
    private var metal: CAMetalLayer { layer as! CAMetalLayer }
    private let device: any MTLDevice, queue: any MTLCommandQueue, pipeline: any MTLRenderPipelineState
    private var texture: (any MTLTexture)?
    private weak var textureOwner: Framebuffer?
    private var link: CADisplayLink?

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
        return PictureView(device, queue, pipeline)
    }

    private init(_ device: any MTLDevice, _ queue: any MTLCommandQueue, _ pipeline: any MTLRenderPipelineState) {
        self.device = device; self.queue = queue; self.pipeline = pipeline
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        metal.device = device
        metal.pixelFormat = .bgra8Unorm
        metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metal.isOpaque = true
        source.wake = { [weak self] in DispatchQueue.main.async { self?.draw() } }
    }
    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        link?.invalidate()
        link = nil
        guard let window else { return }
        let link = window.screen.displayLink(withTarget: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
        self.link = link
        draw()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = window?.screen.nativeScale ?? 2
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        if metal.drawableSize != size { metal.contentsScale = scale; metal.drawableSize = size }
        draw()
    }

    private func draw() { link?.isPaused = false }

    @objc private func tick() {
        link?.isPaused = true                             // until something changes again
        let (buffer, changed) = source.take()
        guard bounds.width > 0, let buffer else { return }
        var areas = changed
        if textureOwner !== buffer {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: buffer.width, height: buffer.height, mipmapped: false)
            d.storageMode = .shared
            texture = device.makeTexture(descriptor: d)
            textureOwner = buffer
            areas = [PixelRect(x: 0, y: 0, width: buffer.width, height: buffer.height)]
        }
        guard let texture else { return }
        buffer.withPixels { base in
            // An area can belong to an earlier, larger screen when the connection has just been replaced.
            for r in areas where r.width > 0 && r.height > 0 && r.x + r.width <= buffer.width && r.y + r.height <= buffer.height {
                texture.replace(region: MTLRegionMake2D(r.x, r.y, r.width, r.height), mipmapLevel: 0, withBytes: base + r.y * buffer.width + r.x, bytesPerRow: buffer.width * 4)
            }
        }
        guard let drawable = metal.nextDrawable(), let commands = queue.makeCommandBuffer() else { draw(); return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0.055, green: 0.06, blue: 0.075, alpha: 1)
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        let r = viewport.rect
        var corners = SIMD4<Float>(Float(r.minX / bounds.width * 2 - 1), Float(1 - r.minY / bounds.height * 2),
                                   Float(r.width / bounds.width * 2), Float(-r.height / bounds.height * 2))
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBytes(&corners, length: 16, index: 0)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        commands.present(drawable)
        commands.commit()
    }

    /// A small copy for the computer's card.
    func snapshot() -> UIImage? {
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
