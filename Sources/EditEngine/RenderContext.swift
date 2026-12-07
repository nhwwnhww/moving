import CoreGraphics
import CoreImage
import Foundation
import Metal

public final class RenderContext: @unchecked Sendable {
    public static let shared = RenderContext()

    public let metalDevice: MTLDevice?
    public let commandQueue: MTLCommandQueue?
    public let workingColorSpace: CGColorSpace
    public let displayColorSpace: CGColorSpace
    public let ciContext: CIContext

    private init() {
        let workingCS = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
            ?? CGColorSpaceCreateDeviceRGB()
        let displayCS = CGColorSpace(name: CGColorSpace.displayP3)
            ?? CGColorSpaceCreateDeviceRGB()
        self.workingColorSpace = workingCS
        self.displayColorSpace = displayCS

        let options: [CIContextOption: Any] = [
            .workingColorSpace: workingCS,
            .workingFormat: CIFormat.RGBAh,
            .useSoftwareRenderer: false,
            .allowLowPower: false,
            .cacheIntermediates: true,
            .highQualityDownsample: true,
        ]

        if let device = MTLCreateSystemDefaultDevice(),
           let queue = device.makeCommandQueue() {
            self.metalDevice = device
            self.commandQueue = queue
            self.ciContext = CIContext(mtlCommandQueue: queue, options: options)
        } else {
            self.metalDevice = nil
            self.commandQueue = nil
            self.ciContext = CIContext(options: options)
        }
    }

    /// Bakes a `CIImage` once on GPU into a persistent `.rgba16Float` private `MTLTexture`
    /// and wraps it back into a zero-copy `CIImage` backed directly by that texture.
    public func bakeToMTLTexture(
        _ image: CIImage,
        colorSpace: CGColorSpace? = nil
    ) -> (texture: MTLTexture, image: CIImage)? {
        guard let device = metalDevice, let queue = commandQueue else {
            return nil
        }

        let rawExtent = image.extent
        guard !rawExtent.isEmpty, !rawExtent.isInfinite else {
            return nil
        }

        let normalized: CIImage
        if rawExtent.origin != .zero {
            normalized = image.transformed(
                by: CGAffineTransform(translationX: -rawExtent.origin.x, y: -rawExtent.origin.y)
            )
        } else {
            normalized = image
        }

        let width = Int(normalized.extent.width.rounded())
        let height = Int(normalized.extent.height.rounded())
        guard width > 0, height > 0 else {
            return nil
        }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private

        guard let texture = device.makeTexture(descriptor: descriptor),
              let commandBuffer = queue.makeCommandBuffer() else {
            return nil
        }

        let cs = colorSpace ?? workingColorSpace
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        ciContext.render(
            normalized,
            to: texture,
            commandBuffer: commandBuffer,
            bounds: bounds,
            colorSpace: cs
        )
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        guard commandBuffer.status == .completed,
              let wrapped = CIImage(mtlTexture: texture, options: [.colorSpace: cs]) else {
            return nil
        }
        return (texture, wrapped)
    }

    public func makeCGImage(
        _ image: CIImage,
        colorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.displayP3)!
    ) -> CGImage? {
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite else {
            return nil
        }
        return makeCGImage(image, from: extent, colorSpace: colorSpace)
    }

    public func makeCGImage(
        _ image: CIImage,
        from rect: CGRect,
        colorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
    ) -> CGImage? {
        let target = rect.intersection(image.extent)
        guard !target.isNull, !target.isEmpty, !target.isInfinite else {
            return nil
        }
        return ciContext.createCGImage(
            image,
            from: target,
            format: .RGBA16,
            colorSpace: colorSpace
        )
    }
}
