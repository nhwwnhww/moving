import AppKit
import CoreGraphics
import EditEngine
import Metal
import MetalKit
import QuartzCore

/// Shared non-interactive `MTKView` subclass and high-precision (`>= 10-bit`, `.rgba16Float`)
/// `CAMetalLayer` configurator used by Photo Develop, Video Viewport, and Video Waveform Scope.
final class NonInteractiveMTKView: MTKView {
    /// Opt-in eager synchronization of `CAMetalLayer.drawableSize` and `MTKView.drawableSize`
    /// during AppKit layout/backing changes so paused views never render into stale-aspect drawables.
    var syncsLayerDrawableSizeImmediately: Bool = false
    var onDrawableSizeDidChange: ((CGSize) -> Void)?
    private var lastSyncedPixelSize: CGSize = .zero

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if syncsLayerDrawableSizeImmediately {
            syncBackingDrawableSize()
        }
    }

    override func layout() {
        super.layout()
        if syncsLayerDrawableSizeImmediately {
            syncBackingDrawableSize()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if syncsLayerDrawableSizeImmediately {
            syncBackingDrawableSize()
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if syncsLayerDrawableSizeImmediately {
            syncBackingDrawableSize()
        }
    }

    @discardableResult
    func syncBackingDrawableSize() -> CGSize {
        let pointSize = bounds.size
        guard pointSize.width > 0, pointSize.height > 0 else {
            return .zero
        }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let rawBacking = window != nil
            ? convertToBacking(pointSize)
            : CGSize(width: pointSize.width * scale, height: pointSize.height * scale)
        let pixelSize = CGSize(
            width: max(1, rawBacking.width.rounded()),
            height: max(1, rawBacking.height.rounded())
        )

        if let metalLayer = layer as? CAMetalLayer {
            if metalLayer.contentsScale != scale {
                metalLayer.contentsScale = scale
            }
            if metalLayer.drawableSize != pixelSize {
                metalLayer.drawableSize = pixelSize
            }
        }
        if drawableSize != pixelSize {
            drawableSize = pixelSize
        }
        if lastSyncedPixelSize != pixelSize {
            lastSyncedPixelSize = pixelSize
            onDrawableSizeDidChange?(pixelSize)
        }
        return pixelSize
    }
}

enum MetalSurfaceHost {
    static let defaultMaximumDrawableCount = 3

    static func colorSpace(for outputSpace: VideoOutputColorSpace) -> CGColorSpace {
        switch outputSpace {
        case .rec709:
            return CGColorSpace(name: CGColorSpace.itur_709) ?? RenderContext.shared.displayColorSpace
        case .displayP3:
            return CGColorSpace(name: CGColorSpace.displayP3) ?? RenderContext.shared.displayColorSpace
        }
    }

    /// Configures an `MTKView` and its backing `CAMetalLayer` for >=10-bit zero-copy Metal rendering.
    static func configureHighPrecisionSurface(
        _ view: MTKView,
        colorSpace: CGColorSpace,
        pixelFormat: MTLPixelFormat = .rgba16Float,
        framebufferOnly: Bool = false,
        isPaused: Bool = true,
        preferredFramesPerSecond: Int = 60,
        maximumDrawableCount: Int = MetalSurfaceHost.defaultMaximumDrawableCount,
        autoResizeDrawable: Bool = true,
        contentsGravity: CALayerContentsGravity? = nil,
        backgroundColor: CGColor? = nil
    ) {
        view.framebufferOnly = framebufferOnly
        view.colorPixelFormat = pixelFormat
        view.colorspace = colorSpace
        view.isPaused = isPaused
        view.enableSetNeedsDisplay = false
        view.preferredFramesPerSecond = preferredFramesPerSecond
        view.autoResizeDrawable = autoResizeDrawable
        view.wantsLayer = true
        view.layer?.isOpaque = true

        if let metalLayer = view.layer as? CAMetalLayer {
            metalLayer.colorspace = colorSpace
            metalLayer.pixelFormat = pixelFormat
            metalLayer.framebufferOnly = framebufferOnly
            metalLayer.presentsWithTransaction = false
            metalLayer.maximumDrawableCount = maximumDrawableCount
            metalLayer.displaySyncEnabled = true
            if let contentsGravity {
                metalLayer.contentsGravity = contentsGravity
            }
            if let backgroundColor {
                metalLayer.backgroundColor = backgroundColor
            }
        }
    }

    static func updateColorSpace(_ view: MTKView, colorSpace: CGColorSpace) {
        view.colorspace = colorSpace
        if let metalLayer = view.layer as? CAMetalLayer {
            metalLayer.colorspace = colorSpace
        }
    }
}
