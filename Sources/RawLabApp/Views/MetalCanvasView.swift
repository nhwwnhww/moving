import AppKit
import Combine
import CoreImage
import EditEngine
import Metal
import MetalKit
import SwiftUI

struct CanvasRenderSnapshot {
    var ciImage: CIImage?
    var rubylithMask: MaskLayer?
    var cropSettings: CropSettings = .none
    var maskBaseDirectory: URL?
    var showHighlightClipping: Bool = false
    var showShadowClipping: Bool = false
    var isCropToolActive: Bool = false
    var canvasPointSize: CGSize = .zero
    var backingScale: CGFloat = 2.0
    var padding: CGFloat = 20.0
    var zoomScale: CGFloat = 1.0
    var panOffset: CGSize = .zero
    var backgroundGray: Double = 0.08
}

/// Non-blocking, latest-frame-wins Metal renderer that writes CoreImage filter graphs
/// directly into `CAMetalDrawable.texture` with zero GPU->CPU readback.
final class MetalCanvasRenderer: NSObject, MTKViewDelegate {
    private let stateLock = NSLock()
    private var latestSnapshot = CanvasRenderSnapshot()
    private var drawablePixelSize: CGSize = .zero
    private var isDirty: Bool = false
    private weak var metalLayer: CAMetalLayer?

    private let inFlightSemaphore = DispatchSemaphore(value: 1)
    private let renderQueue = DispatchQueue(
        label: "com.rawlab.metal.canvas",
        qos: .userInteractive
    )

    private var cancellables: Set<AnyCancellable> = []

    func attach(to view: MTKView) {
        view.delegate = self
        stateLock.lock()
        metalLayer = view.layer as? CAMetalLayer
        drawablePixelSize = view.drawableSize
        isDirty = true
        stateLock.unlock()
        triggerRenderIfIdle()
    }

    func detach() {
        cancellables.removeAll()
        stateLock.lock()
        metalLayer = nil
        isDirty = false
        stateLock.unlock()
    }

    @MainActor
    func bind(frameBus: CanvasFrameBus, zoomState: ZoomController) {
        cancellables.removeAll()

        applyFrameBusState(frameBus.state)
        updateViewport(zoomScale: zoomState.zoomScale, panOffset: zoomState.panOffset)

        frameBus.subject
            .sink { [weak self] busState in
                self?.applyFrameBusState(busState)
            }
            .store(in: &cancellables)

        zoomState.$zoomScale
            .sink { [weak self] newScale in
                self?.updateZoomScale(newScale)
            }
            .store(in: &cancellables)

        zoomState.$panOffset
            .sink { [weak self] newPan in
                self?.updatePanOffset(newPan)
            }
            .store(in: &cancellables)
    }

    func applyFrameBusState(_ busState: CanvasFrameBus.State) {
        stateLock.lock()
        latestSnapshot.ciImage = busState.ciImage
        latestSnapshot.rubylithMask = busState.rubylithMask
        latestSnapshot.cropSettings = busState.cropSettings
        latestSnapshot.maskBaseDirectory = busState.maskBaseDirectory
        latestSnapshot.showHighlightClipping = busState.showHighlightClipping
        latestSnapshot.showShadowClipping = busState.showShadowClipping
        latestSnapshot.isCropToolActive = busState.isCropToolActive
        latestSnapshot.padding = busState.isFullscreenPreview ? 8.0 : 20.0
        latestSnapshot.backgroundGray = busState.isFullscreenPreview ? 0.0 : 0.08
        isDirty = true
        stateLock.unlock()
        triggerRenderIfIdle()
    }

    func updateLayout(
        canvasPointSize: CGSize,
        backingScale: CGFloat,
        isCropToolActive: Bool,
        isFullscreenPreview: Bool,
        drawableSize: CGSize,
        metalLayer: CAMetalLayer?
    ) {
        stateLock.lock()
        latestSnapshot.canvasPointSize = canvasPointSize
        latestSnapshot.backingScale = max(1.0, backingScale)
        latestSnapshot.isCropToolActive = isCropToolActive
        latestSnapshot.padding = isFullscreenPreview ? 8.0 : 20.0
        latestSnapshot.backgroundGray = isFullscreenPreview ? 0.0 : 0.08
        if drawableSize.width >= 1, drawableSize.height >= 1 {
            drawablePixelSize = drawableSize
        }
        if let metalLayer {
            self.metalLayer = metalLayer
        }
        isDirty = true
        stateLock.unlock()
        triggerRenderIfIdle()
    }

    func updateViewport(zoomScale: CGFloat, panOffset: CGSize) {
        stateLock.lock()
        latestSnapshot.zoomScale = zoomScale
        latestSnapshot.panOffset = panOffset
        isDirty = true
        stateLock.unlock()
        triggerRenderIfIdle()
    }

    private func updateZoomScale(_ zoomScale: CGFloat) {
        stateLock.lock()
        latestSnapshot.zoomScale = zoomScale
        isDirty = true
        stateLock.unlock()
        triggerRenderIfIdle()
    }

    private func updatePanOffset(_ panOffset: CGSize) {
        stateLock.lock()
        latestSnapshot.panOffset = panOffset
        isDirty = true
        stateLock.unlock()
        triggerRenderIfIdle()
    }

    // MARK: - MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        stateLock.lock()
        drawablePixelSize = size
        metalLayer = view.layer as? CAMetalLayer
        isDirty = true
        stateLock.unlock()
        triggerRenderIfIdle()
    }

    func draw(in view: MTKView) {
        stateLock.lock()
        drawablePixelSize = view.drawableSize
        metalLayer = view.layer as? CAMetalLayer
        isDirty = true
        stateLock.unlock()
        triggerRenderIfIdle()
    }

    // MARK: - Latest-Frame-Wins Render Scheduling

    private func triggerRenderIfIdle() {
        let sem = inFlightSemaphore
        guard sem.wait(timeout: .now()) == .success else {
            return
        }
        renderQueue.async { [weak self, sem] in
            guard let self else {
                sem.signal()
                return
            }
            self.executeRenderPass(semaphore: sem)
        }
    }

    private func retriggerIfDirty() {
        stateLock.lock()
        let needsAnotherPass = isDirty
        stateLock.unlock()
        if needsAnotherPass {
            triggerRenderIfIdle()
        }
    }

    private func executeRenderPass(semaphore: DispatchSemaphore) {
        stateLock.lock()
        let snapshot = latestSnapshot
        let size = drawablePixelSize
        let layer = metalLayer
        isDirty = false
        stateLock.unlock()

        guard size.width >= 1,
              size.height >= 1,
              let layer,
              let commandQueue = RenderContext.shared.commandQueue else {
            semaphore.signal()
            return
        }

        autoreleasepool {
            guard let drawable = layer.nextDrawable() else {
                semaphore.signal()
                return
            }

            let dw = drawable.texture.width
            let dh = drawable.texture.height
            guard dw >= 1, dh >= 1,
                  let commandBuffer = commandQueue.makeCommandBuffer() else {
                semaphore.signal()
                return
            }

            let drawableBounds = CGRect(x: 0, y: 0, width: dw, height: dh)
            let composed = composeImage(
                snapshot: snapshot,
                drawableWidth: dw,
                drawableHeight: dh
            )

            let destination = CIRenderDestination(
                width: dw,
                height: dh,
                pixelFormat: .rgba16Float,
                commandBuffer: commandBuffer,
                mtlTextureProvider: { drawable.texture }
            )
            destination.colorSpace = RenderContext.shared.displayColorSpace
            destination.alphaMode = .premultiplied
            destination.isFlipped = true

            do {
                _ = try RenderContext.shared.ciContext.startTask(
                    toRender: composed,
                    from: drawableBounds,
                    to: destination,
                    at: .zero
                )
            } catch {
                semaphore.signal()
                return
            }

            commandBuffer.present(drawable)
            commandBuffer.addCompletedHandler { [weak self, semaphore] _ in
                semaphore.signal()
                self?.retriggerIfDirty()
            }
            commandBuffer.commit()
        }
    }

    private func composeImage(
        snapshot: CanvasRenderSnapshot,
        drawableWidth: Int,
        drawableHeight: Int
    ) -> CIImage {
        let dw = CGFloat(drawableWidth)
        let dh = CGFloat(drawableHeight)
        let drawableBounds = CGRect(x: 0, y: 0, width: dw, height: dh)

        let bgColor = CIColor(
            red: snapshot.backgroundGray,
            green: snapshot.backgroundGray,
            blue: snapshot.backgroundGray,
            alpha: 1.0,
            colorSpace: RenderContext.shared.displayColorSpace
        ) ?? CIColor(
            red: snapshot.backgroundGray,
            green: snapshot.backgroundGray,
            blue: snapshot.backgroundGray,
            alpha: 1.0
        )
        let background = CIImage(color: bgColor).cropped(to: drawableBounds)

        guard var img = snapshot.ciImage,
              !img.extent.isEmpty,
              !img.extent.isInfinite else {
            return background
        }

        if img.extent.origin != .zero {
            img = img.transformed(
                by: CGAffineTransform(
                    translationX: -img.extent.origin.x,
                    y: -img.extent.origin.y
                )
            )
        }

        if let rubylith = snapshot.rubylithMask {
            img = MaskOverlayRenderer.applyRubylith(
                to: img,
                mask: rubylith,
                crop: snapshot.cropSettings,
                baseDirectory: snapshot.maskBaseDirectory
            )
        }

        if snapshot.showHighlightClipping || snapshot.showShadowClipping {
            img = ClippingOverlayRenderer.apply(
                to: img,
                showHighlights: snapshot.showHighlightClipping,
                showShadows: snapshot.showShadowClipping
            )
        }

        if img.extent.origin != .zero {
            img = img.transformed(
                by: CGAffineTransform(
                    translationX: -img.extent.origin.x,
                    y: -img.extent.origin.y
                )
            )
        }

        let imgSize = img.extent.size
        guard imgSize.width > 0, imgSize.height > 0 else {
            return background
        }

        let canvasPts: CGSize = (snapshot.canvasPointSize.width > 1 && snapshot.canvasPointSize.height > 1)
            ? snapshot.canvasPointSize
            : CGSize(
                width: dw / max(1.0, snapshot.backingScale),
                height: dh / max(1.0, snapshot.backingScale)
            )

        let scaleX = dw / max(1.0, canvasPts.width)
        let scaleY = dh / max(1.0, canvasPts.height)

        let fitted = developFittedRect(
            imageSize: imgSize,
            in: canvasPts,
            padding: snapshot.padding
        )
        let effectiveScale: CGFloat = snapshot.isCropToolActive
            ? 1.0
            : max(1.0, snapshot.zoomScale)
        let displayPts = CGSize(
            width: fitted.width * effectiveScale,
            height: fitted.height * effectiveScale
        )
        let activePan: CGSize = effectiveScale > 1.005
            ? developClampedPan(snapshot.panOffset, displaySize: displayPts, canvasSize: canvasPts)
            : .zero

        let displayW = displayPts.width * scaleX
        let displayH = displayPts.height * scaleY
        let sx = displayW / imgSize.width
        let sy = displayH / imgSize.height

        // CoreImage coordinate system is bottom-up (+Y up), whereas SwiftUI panOffset is top-down (+Y down).
        let cx = dw * 0.5 + activePan.width * scaleX
        let cy = dh * 0.5 - activePan.height * scaleY
        let tx = cx - displayW * 0.5
        let ty = cy - displayH * 0.5

        let transform = CGAffineTransform.identity
            .translatedBy(x: tx, y: ty)
            .scaledBy(x: sx, y: sy)

        let positioned = img.transformed(by: transform)
        return positioned.composited(over: background).cropped(to: drawableBounds)
    }
}

private final class NonInteractiveCanvasMTKView: MTKView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

struct MetalDevelopCanvasView: NSViewRepresentable {
    let frameBus: CanvasFrameBus
    let zoomState: ZoomController
    let canvasPointSize: CGSize
    let isCropToolActive: Bool
    let isFullscreenPreview: Bool

    func makeCoordinator() -> MetalCanvasRenderer {
        MetalCanvasRenderer()
    }

    func makeNSView(context: Context) -> MTKView {
        let view = NonInteractiveCanvasMTKView(
            frame: CGRect(origin: .zero, size: canvasPointSize),
            device: RenderContext.shared.metalDevice
        )
        view.framebufferOnly = false
        view.colorPixelFormat = .rgba16Float
        view.colorspace = RenderContext.shared.displayColorSpace
        view.isPaused = true
        view.enableSetNeedsDisplay = false
        view.autoResizeDrawable = true
        view.wantsLayer = true
        view.layer?.isOpaque = true

        if let metalLayer = view.layer as? CAMetalLayer {
            metalLayer.colorspace = RenderContext.shared.displayColorSpace
            metalLayer.pixelFormat = .rgba16Float
            metalLayer.framebufferOnly = false
            metalLayer.presentsWithTransaction = false
            metalLayer.maximumDrawableCount = 3
            metalLayer.displaySyncEnabled = true
        }

        context.coordinator.bind(frameBus: frameBus, zoomState: zoomState)
        context.coordinator.attach(to: view)
        let backingScale = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        context.coordinator.updateLayout(
            canvasPointSize: canvasPointSize,
            backingScale: backingScale,
            isCropToolActive: isCropToolActive,
            isFullscreenPreview: isFullscreenPreview,
            drawableSize: view.drawableSize,
            metalLayer: view.layer as? CAMetalLayer
        )
        return view
    }

    func updateNSView(_ nsView: MTKView, context: Context) {
        let backingScale = nsView.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        context.coordinator.updateLayout(
            canvasPointSize: canvasPointSize,
            backingScale: backingScale,
            isCropToolActive: isCropToolActive,
            isFullscreenPreview: isFullscreenPreview,
            drawableSize: nsView.drawableSize,
            metalLayer: nsView.layer as? CAMetalLayer
        )
    }

    static func dismantleNSView(_ nsView: MTKView, coordinator: MetalCanvasRenderer) {
        nsView.delegate = nil
        coordinator.detach()
    }
}
