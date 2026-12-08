import CoreMedia
import CoreVideo
import EditEngine
import Foundation
import Metal
import os
import QuartzCore
import simd

/// Zero-copy, >=10-bit Metal video grading and presentation renderer.
/// Owns `CVMetalTextureCache` (strictly serialized onto `renderQueue`), `.rgba16Float` intermediate
/// grading target, 1x1/1x1x1 dummy textures, 3D LUT cache, and optional single-command-buffer GPU waveform pass.
public final class VideoMetalRenderer: VideoFrameRendering, @unchecked Sendable {
    public static let maxInFlightFrames = 3
    public static let defaultBackgroundGray: Float = 0.0
    private static let computeThreadgroupWidth = 16
    private static let computeThreadgroupHeight = 16

    public let device: MTLDevice
    public let commandQueue: MTLCommandQueue
    public let shaderLibrary: VideoShaderLibrary
    public let waveformEngine: VideoWaveformEngine
    public let lutCache: CubeLUTTextureCache

    private let renderQueue = DispatchQueue(
        label: "com.moving.video.metal",
        qos: .userInteractive
    )
    private let inFlightSemaphore = DispatchSemaphore(value: VideoMetalRenderer.maxInFlightFrames)
    private var textureCache: CVMetalTextureCache?

    private let dummyChromaTexture: MTLTexture
    private let dummyLUTTexture: MTLTexture

    /// Owned exclusively by `renderQueue` for live playback frames.
    private var gradedTexture: MTLTexture?

    private struct RenderState {
        var mainLayer: CAMetalLayer?
        var mainDrawableSize: CGSize = .zero
        var waveformLayer: CAMetalLayer?
        var waveformDrawableSize: CGSize = .zero
        var orientation: VideoDisplayOrientation = .upright
        var grade: VideoGradeSettings = .default
        var crop: VideoCropSettings = .full
        var isEditingCrop: Bool = false
        var lutURL: URL?
        var waveformMode: WaveformDisplayMode = .luma
        var isWaveformVisible: Bool = true
        var backgroundGray: Float = VideoMetalRenderer.defaultBackgroundGray
        var lastPixelBuffer: CVPixelBuffer?
        var lastPresentationTime: CMTime = .invalid
        var isDirty: Bool = false
    }

    private struct RenderSnapshot {
        let mainLayer: CAMetalLayer?
        let mainDrawableSize: CGSize
        let waveformLayer: CAMetalLayer?
        let waveformDrawableSize: CGSize
        let orientation: VideoDisplayOrientation
        let grade: VideoGradeSettings
        let crop: VideoCropSettings
        let isEditingCrop: Bool
        let lutURL: URL?
        let waveformMode: WaveformDisplayMode
        let isWaveformVisible: Bool
        let backgroundGray: Float
        let pixelBuffer: CVPixelBuffer?
    }

    private let stateLock = OSAllocatedUnfairLock<RenderState>(initialState: RenderState())

    public init(
        device: MTLDevice? = RenderContext.shared.metalDevice,
        commandQueue: MTLCommandQueue? = RenderContext.shared.commandQueue
    ) throws {
        guard let device = device ?? MTLCreateSystemDefaultDevice(),
              let queue = commandQueue ?? device.makeCommandQueue() else {
            throw VideoEngineError.metalUnavailable
        }
        self.device = device
        self.commandQueue = queue
        self.shaderLibrary = try VideoShaderLibrary.shared(for: device)
        self.waveformEngine = try VideoWaveformEngine(device: device, shaderLibrary: shaderLibrary)
        self.lutCache = CubeLUTTextureCache(device: device)

        self.dummyChromaTexture = try Self.makeDummyChromaTexture(device: device)
        self.dummyLUTTexture = try Self.makeDummyLUTTexture(device: device)

        var cache: CVMetalTextureCache?
        let status = CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        guard status == kCVReturnSuccess, let cache else {
            throw VideoEngineError.textureCacheCreationFailed(status)
        }
        self.textureCache = cache
    }

    deinit {
        if let cache = textureCache {
            renderQueue.async {
                CVMetalTextureCacheFlush(cache, 0)
            }
        }
    }

    // MARK: - VideoFrameRendering

    public func attachMainLayer(_ layer: CAMetalLayer?, drawableSize: CGSize) {
        let changed = stateLock.withLockUnchecked { state -> Bool in
            guard state.mainLayer !== layer || state.mainDrawableSize != drawableSize else {
                return false
            }
            state.mainLayer = layer
            state.mainDrawableSize = drawableSize
            state.isDirty = true
            return true
        }
        if changed {
            triggerRenderIfAvailable()
        }
    }

    public func attachWaveformLayer(_ layer: CAMetalLayer?, drawableSize: CGSize) {
        let changed = stateLock.withLockUnchecked { state -> Bool in
            guard state.waveformLayer !== layer || state.waveformDrawableSize != drawableSize else {
                return false
            }
            state.waveformLayer = layer
            state.waveformDrawableSize = drawableSize
            state.isDirty = true
            return true
        }
        if changed {
            triggerRenderIfAvailable()
        }
    }

    public func updateMainDrawableSize(_ size: CGSize) {
        let changed = stateLock.withLockUnchecked { state -> Bool in
            guard state.mainDrawableSize != size else { return false }
            state.mainDrawableSize = size
            state.isDirty = true
            return true
        }
        if changed {
            triggerRenderIfAvailable()
        }
    }

    public func updateWaveformDrawableSize(_ size: CGSize) {
        let changed = stateLock.withLockUnchecked { state -> Bool in
            guard state.waveformDrawableSize != size else { return false }
            state.waveformDrawableSize = size
            state.isDirty = true
            return true
        }
        if changed {
            triggerRenderIfAvailable()
        }
    }

    public func updateVideoOrientation(_ orientation: VideoDisplayOrientation) {
        let changed = stateLock.withLockUnchecked { state -> Bool in
            guard state.orientation != orientation else { return false }
            state.orientation = orientation
            state.isDirty = true
            return true
        }
        if changed {
            triggerRenderIfAvailable()
        }
    }

    public func updateGrade(_ grade: VideoGradeSettings, lutURL: URL?) {
        stateLock.withLockUnchecked { state in
            state.grade = grade
            state.lutURL = lutURL
            state.isDirty = true
        }
        triggerRenderIfAvailable()
    }

    public func updateCrop(_ crop: VideoCropSettings, isEditingCrop: Bool) {
        let changed = stateLock.withLockUnchecked { state -> Bool in
            guard state.crop != crop || state.isEditingCrop != isEditingCrop else {
                return false
            }
            state.crop = crop
            state.isEditingCrop = isEditingCrop
            state.isDirty = true
            return true
        }
        if changed {
            triggerRenderIfAvailable()
        }
    }

    public func updateWaveformMode(_ mode: WaveformDisplayMode, isVisible: Bool) {
        let changed = stateLock.withLockUnchecked { state -> Bool in
            guard state.waveformMode != mode || state.isWaveformVisible != isVisible else {
                return false
            }
            state.waveformMode = mode
            state.isWaveformVisible = isVisible
            state.isDirty = true
            return true
        }
        if changed {
            triggerRenderIfAvailable()
        }
    }

    public func updateBackgroundGray(_ gray: Float) {
        let changed = stateLock.withLockUnchecked { state -> Bool in
            guard state.backgroundGray != gray else { return false }
            state.backgroundGray = gray
            state.isDirty = true
            return true
        }
        if changed {
            triggerRenderIfAvailable()
        }
    }

    public func submitPixelBuffer(_ pixelBuffer: CVPixelBuffer, presentationTime: CMTime) {
        stateLock.withLockUnchecked { state in
            state.lastPixelBuffer = pixelBuffer
            state.lastPresentationTime = presentationTime
            state.isDirty = true
        }
        triggerRenderIfAvailable()
    }

    public func renderCurrentFrame() {
        stateLock.withLockUnchecked { state in
            state.isDirty = true
        }
        triggerRenderIfAvailable()
    }

    public func clearFrameAndFlushCache() {
        stateLock.withLockUnchecked { state in
            state.lastPixelBuffer = nil
            state.lastPresentationTime = .invalid
            state.isDirty = true
        }
        let cache = textureCache
        renderQueue.async { [weak self] in
            if let cache {
                CVMetalTextureCacheFlush(cache, 0)
            }
            self?.triggerRenderIfAvailable()
        }
    }

    // MARK: - Headless Offscreen Grading (Testing / Verification)

    /// Headless GPU grading entry point for unit & verification tests (zero-copy `CVPixelBuffer` -> `.rgba16Float` `MTLTexture`).
    public func gradePixelBufferOffscreen(
        _ pixelBuffer: CVPixelBuffer,
        grade: VideoGradeSettings,
        crop: VideoCropSettings = .full,
        orientation: VideoDisplayOrientation = .upright,
        lutURL: URL? = nil
    ) throws -> MTLTexture {
        let cachedLUT: CubeLUTTextureCache.CachedLUT?
        if let lutURL {
            cachedLUT = try lutCache.texture(for: lutURL)
        } else {
            cachedLUT = nil
        }

        return try renderQueue.sync {
            guard let cache = textureCache else {
                throw VideoEngineError.pipelineCreationFailed("CVMetalTextureCache unavailable.")
            }
            let pixelFormat = CVPixelBufferGetPixelFormatType(pixelBuffer)
            guard let descriptor = VideoPixelFormatDescriptor.descriptor(for: pixelFormat) else {
                throw VideoEngineError.unsupportedPixelFormat(pixelFormat)
            }

            let bound = try bindInputTextures(
                pixelBuffer: pixelBuffer,
                descriptor: descriptor,
                cache: cache
            )
            let baseDims = orientation.displayDimensions(forWidth: bound.srcWidth, height: bound.srcHeight)
            let outDims = crop.croppedDimensions(sourceWidth: baseDims.width, sourceHeight: baseDims.height)
            let outDesc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float,
                width: max(1, outDims.width),
                height: max(1, outDims.height),
                mipmapped: false
            )
            outDesc.usage = [.shaderRead, .shaderWrite]
            outDesc.storageMode = .shared
            guard let outTexture = device.makeTexture(descriptor: outDesc) else {
                throw VideoEngineError.pipelineCreationFailed("Failed to allocate offscreen .rgba16Float texture.")
            }
            outTexture.label = "Moving.OffscreenGradedFrame"

            guard let commandBuffer = commandQueue.makeCommandBuffer() else {
                throw VideoEngineError.metalUnavailable
            }
            commandBuffer.label = "Moving.OffscreenGrade"

            var uniforms = makeGradingUniforms(
                pixelBuffer: pixelBuffer,
                descriptor: descriptor,
                grade: grade,
                crop: crop,
                orientation: orientation,
                cachedLUT: cachedLUT
            )

            encodeGradingPass(
                commandBuffer: commandBuffer,
                lumaTexture: bound.lumaTexture,
                chromaTexture: bound.chromaTexture,
                outputTexture: outTexture,
                lutTexture: cachedLUT?.texture ?? dummyLUTTexture,
                uniforms: &uniforms
            )

            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()

            if let error = commandBuffer.error {
                throw error
            }
            _ = bound.retained
            return outTexture
        }
    }

    /// Zero-copy GPU grading directly from an input `CVPixelBuffer` (10-bit YCbCr/RGBA) into a
    /// Metal-compatible `.rgba16Float` output `CVPixelBuffer` for hardware VideoToolbox export.
    public func renderPixelBuffer(
        _ inputPixelBuffer: CVPixelBuffer,
        into outputPixelBuffer: CVPixelBuffer,
        grade: VideoGradeSettings,
        crop: VideoCropSettings = .full,
        orientation: VideoDisplayOrientation = .upright,
        lutURL: URL? = nil,
        textureCache overrideCache: CVMetalTextureCache? = nil
    ) throws {
        let cachedLUT: CubeLUTTextureCache.CachedLUT?
        if let lutURL {
            cachedLUT = try lutCache.texture(for: lutURL)
        } else {
            cachedLUT = nil
        }

        let executeRender: (CVMetalTextureCache) throws -> Void = { cache in
            let pixelFormat = CVPixelBufferGetPixelFormatType(inputPixelBuffer)
            guard let descriptor = VideoPixelFormatDescriptor.descriptor(for: pixelFormat) else {
                throw VideoEngineError.unsupportedPixelFormat(pixelFormat)
            }

            let bound = try self.bindInputTextures(
                pixelBuffer: inputPixelBuffer,
                descriptor: descriptor,
                cache: cache
            )

            let outWidth = CVPixelBufferGetWidth(outputPixelBuffer)
            let outHeight = CVPixelBufferGetHeight(outputPixelBuffer)
            var outCVTex: CVMetalTexture?
            let outStatus = CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault,
                cache,
                outputPixelBuffer,
                nil,
                .rgba16Float,
                max(1, outWidth),
                max(1, outHeight),
                0,
                &outCVTex
            )
            guard outStatus == kCVReturnSuccess,
                  let outCVTex,
                  let outMTL = CVMetalTextureGetTexture(outCVTex) else {
                throw VideoEngineError.textureCacheCreationFailed(outStatus)
            }

            guard let commandBuffer = self.commandQueue.makeCommandBuffer() else {
                throw VideoEngineError.metalUnavailable
            }
            commandBuffer.label = "Moving.ExportGrade"

            var uniforms = self.makeGradingUniforms(
                pixelBuffer: inputPixelBuffer,
                descriptor: descriptor,
                grade: grade,
                crop: crop,
                orientation: orientation,
                cachedLUT: cachedLUT
            )

            self.encodeGradingPass(
                commandBuffer: commandBuffer,
                lumaTexture: bound.lumaTexture,
                chromaTexture: bound.chromaTexture,
                outputTexture: outMTL,
                lutTexture: cachedLUT?.texture ?? self.dummyLUTTexture,
                uniforms: &uniforms
            )

            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()

            if let error = commandBuffer.error {
                throw error
            }
            _ = bound.retained
            _ = outCVTex
        }

        if let overrideCache {
            try executeRender(overrideCache)
        } else {
            try renderQueue.sync {
                guard let cache = textureCache else {
                    throw VideoEngineError.pipelineCreationFailed("CVMetalTextureCache unavailable.")
                }
                try executeRender(cache)
            }
        }
    }

    // MARK: - Live Render Execution

    private func triggerRenderIfAvailable() {
        guard inFlightSemaphore.wait(timeout: .now()) == .success else {
            return
        }
        let semaphore = inFlightSemaphore
        renderQueue.async { [weak self, semaphore] in
            guard let self else {
                semaphore.signal()
                return
            }
            self.executeRenderOnQueue(semaphore: semaphore)
        }
    }

    private func retriggerIfDirty() {
        let dirty = stateLock.withLockUnchecked { $0.isDirty }
        if dirty {
            triggerRenderIfAvailable()
        }
    }

    private func executeRenderOnQueue(semaphore: DispatchSemaphore) {
        let snapshot: RenderSnapshot? = stateLock.withLockUnchecked { state in
            guard state.isDirty else { return nil }
            state.isDirty = false
            return RenderSnapshot(
                mainLayer: state.mainLayer,
                mainDrawableSize: state.mainDrawableSize,
                waveformLayer: state.waveformLayer,
                waveformDrawableSize: state.waveformDrawableSize,
                orientation: state.orientation,
                grade: state.grade,
                crop: state.crop,
                isEditingCrop: state.isEditingCrop,
                lutURL: state.lutURL,
                waveformMode: state.waveformMode,
                isWaveformVisible: state.isWaveformVisible,
                backgroundGray: state.backgroundGray,
                pixelBuffer: state.lastPixelBuffer
            )
        }

        guard let snapshot else {
            semaphore.signal()
            return
        }

        let needsMain = snapshot.mainLayer != nil &&
            snapshot.mainDrawableSize.width >= 1 &&
            snapshot.mainDrawableSize.height >= 1
        let needsWaveform = snapshot.isWaveformVisible &&
            snapshot.waveformLayer != nil &&
            snapshot.waveformDrawableSize.width >= 1 &&
            snapshot.waveformDrawableSize.height >= 1

        guard needsMain || needsWaveform else {
            semaphore.signal()
            return
        }

        let mainDrawable = needsMain ? snapshot.mainLayer?.nextDrawable() : nil
        let waveformDrawable = needsWaveform ? snapshot.waveformLayer?.nextDrawable() : nil

        guard mainDrawable != nil || waveformDrawable != nil else {
            semaphore.signal()
            return
        }

        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            semaphore.signal()
            return
        }
        commandBuffer.label = "Moving.VideoFrame"

        var retainedObjects: [AnyObject] = []

        if let pixelBuffer = snapshot.pixelBuffer,
           let cache = textureCache,
           let descriptor = VideoPixelFormatDescriptor.descriptor(
               for: CVPixelBufferGetPixelFormatType(pixelBuffer)
           ),
           let bound = try? bindInputTextures(
               pixelBuffer: pixelBuffer,
               descriptor: descriptor,
               cache: cache
           ) {
            retainedObjects = bound.retained
            let baseDims = snapshot.orientation.displayDimensions(
                forWidth: bound.srcWidth,
                height: bound.srcHeight
            )
            let effectiveCrop = snapshot.isEditingCrop ? .full : snapshot.crop
            let outDims = effectiveCrop.croppedDimensions(
                sourceWidth: baseDims.width,
                sourceHeight: baseDims.height
            )
            let effectiveAspect = VideoViewportGeometry.effectiveAspectRatio(
                sourceWidth: baseDims.width,
                sourceHeight: baseDims.height,
                crop: snapshot.crop,
                isEditingCrop: snapshot.isEditingCrop
            )
            if let graded = ensureGradedTexture(width: outDims.width, height: outDims.height) {
                let cachedLUT = snapshot.lutURL.flatMap { lutCache.cachedTexture(for: $0) }
                var uniforms = makeGradingUniforms(
                    pixelBuffer: pixelBuffer,
                    descriptor: descriptor,
                    grade: snapshot.grade,
                    crop: effectiveCrop,
                    orientation: snapshot.orientation,
                    cachedLUT: cachedLUT
                )

                encodeGradingPass(
                    commandBuffer: commandBuffer,
                    lumaTexture: bound.lumaTexture,
                    chromaTexture: bound.chromaTexture,
                    outputTexture: graded,
                    lutTexture: cachedLUT?.texture ?? dummyLUTTexture,
                    uniforms: &uniforms
                )

                if let waveformDrawable {
                    let samplesPerColumn = waveformEngine.encodeAccumulate(
                        commandBuffer: commandBuffer,
                        gradedTexture: graded,
                        outputColorSpace: snapshot.grade.outputSpace
                    )
                    waveformEngine.encodeDisplay(
                        commandBuffer: commandBuffer,
                        drawable: waveformDrawable,
                        mode: snapshot.waveformMode,
                        samplesPerColumn: samplesPerColumn
                    )
                }

                if let mainDrawable {
                    if let layerSize = snapshot.mainLayer?.drawableSize,
                       layerSize.width >= 1,
                       layerSize.height >= 1 {
                        let expectedW = Int(layerSize.width.rounded())
                        let expectedH = Int(layerSize.height.rounded())
                        if expectedW != mainDrawable.texture.width || expectedH != mainDrawable.texture.height {
                            stateLock.withLockUnchecked { state in
                                state.isDirty = true
                            }
                        }
                    }
                    encodeDisplayPass(
                        commandBuffer: commandBuffer,
                        gradedTexture: graded,
                        drawable: mainDrawable,
                        effectiveAspect: effectiveAspect,
                        backgroundGray: snapshot.backgroundGray
                    )
                }
            } else {
                encodeClearPasses(
                    commandBuffer: commandBuffer,
                    mainDrawable: mainDrawable,
                    waveformDrawable: waveformDrawable,
                    waveformMode: snapshot.waveformMode,
                    backgroundGray: snapshot.backgroundGray
                )
            }
        } else {
            encodeClearPasses(
                commandBuffer: commandBuffer,
                mainDrawable: mainDrawable,
                waveformDrawable: waveformDrawable,
                waveformMode: snapshot.waveformMode,
                backgroundGray: snapshot.backgroundGray
            )
        }

        if let mainDrawable {
            commandBuffer.present(mainDrawable)
        }
        if let waveformDrawable {
            commandBuffer.present(waveformDrawable)
        }

        commandBuffer.addCompletedHandler { [weak self] _ in
            _ = retainedObjects
            semaphore.signal()
            self?.retriggerIfDirty()
        }
        commandBuffer.commit()
    }

    // MARK: - Private Metal Helpers

    private struct BoundInputTextures {
        let lumaTexture: MTLTexture
        let chromaTexture: MTLTexture
        let srcWidth: Int
        let srcHeight: Int
        let retained: [AnyObject]
    }

    private func bindInputTextures(
        pixelBuffer: CVPixelBuffer,
        descriptor: VideoPixelFormatDescriptor,
        cache: CVMetalTextureCache
    ) throws -> BoundInputTextures {
        let lumaDims = VideoPixelFormatDescriptor.planeDimensions(of: pixelBuffer, plane: 0)
        guard lumaDims.width > 0, lumaDims.height > 0 else {
            throw VideoEngineError.unsupportedPixelFormat(descriptor.osType)
        }

        var lumaCVTex: CVMetalTexture?
        let lumaStatus = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            cache,
            pixelBuffer,
            nil,
            descriptor.lumaPixelFormat,
            lumaDims.width,
            lumaDims.height,
            0,
            &lumaCVTex
        )
        guard lumaStatus == kCVReturnSuccess,
              let lumaCVTex,
              let lumaMTL = CVMetalTextureGetTexture(lumaCVTex) else {
            throw VideoEngineError.textureCacheCreationFailed(lumaStatus)
        }

        var retained: [AnyObject] = [pixelBuffer, lumaCVTex]
        let chromaMTL: MTLTexture

        if !descriptor.isRGBA, let chromaFormat = descriptor.chromaPixelFormat {
            let chromaDims = VideoPixelFormatDescriptor.planeDimensions(of: pixelBuffer, plane: 1)
            var chromaCVTex: CVMetalTexture?
            let chromaStatus = CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault,
                cache,
                pixelBuffer,
                nil,
                chromaFormat,
                chromaDims.width,
                chromaDims.height,
                1,
                &chromaCVTex
            )
            guard chromaStatus == kCVReturnSuccess,
                  let chromaCVTex,
                  let resolvedChroma = CVMetalTextureGetTexture(chromaCVTex) else {
                throw VideoEngineError.textureCacheCreationFailed(chromaStatus)
            }
            retained.append(chromaCVTex)
            chromaMTL = resolvedChroma
        } else {
            chromaMTL = dummyChromaTexture
        }

        return BoundInputTextures(
            lumaTexture: lumaMTL,
            chromaTexture: chromaMTL,
            srcWidth: lumaDims.width,
            srcHeight: lumaDims.height,
            retained: retained
        )
    }

    private func ensureGradedTexture(width: Int, height: Int) -> MTLTexture? {
        let safeW = max(1, width)
        let safeH = max(1, height)
        if let existing = gradedTexture, existing.width == safeW, existing.height == safeH {
            return existing
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: safeW,
            height: safeH,
            mipmapped: false
        )
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .private
        let created = device.makeTexture(descriptor: desc)
        created?.label = "Moving.GradedFrame"
        gradedTexture = created
        return created
    }

    private func makeGradingUniforms(
        pixelBuffer: CVPixelBuffer,
        descriptor: VideoPixelFormatDescriptor,
        grade: VideoGradeSettings,
        crop: VideoCropSettings = .full,
        orientation: VideoDisplayOrientation,
        cachedLUT: CubeLUTTextureCache.CachedLUT?
    ) -> GradingUniforms {
        let hasPrimary = !grade.primary.isDefault
        var flags: GradingFlags = []
        if descriptor.isRGBA {
            flags.insert(.inputIsRGBA)
        }
        if ColorScience.isIdentityCST(input: grade.inputSpace, output: grade.outputSpace) && !hasPrimary {
            flags.insert(.bypassCST)
        }
        if hasPrimary {
            flags.insert(.hasPrimaryGrade)
        }
        if grade.inputSpace.isLog {
            flags.insert(.inputIsCanonLog3)
            if grade.toneMapping == .softRollOff {
                flags.insert(.applySoftRollOff)
            }
        }
        if grade.outputSpace == .displayP3 {
            flags.insert(.outputIsDisplayP3)
        }
        if cachedLUT != nil {
            flags.insert(.hasLUT)
            if grade.lutPlacement == .cameraInput {
                flags.insert(.lutAtCameraInput)
            }
            if grade.lutInterpolation == .tetrahedral {
                flags.insert(.lutTetrahedral)
            }
        }

        let ycbcrToRGB: simd_float3x3
        let ycbcrParams0: SIMD4<Float>
        let ycbcrParams1: SIMD4<Float>
        let intensity = Float(grade.lutIntensity)

        if descriptor.isRGBA {
            ycbcrToRGB = matrix_identity_float3x3
            ycbcrParams0 = .zero
            ycbcrParams1 = SIMD4<Float>(1, 1, 0, intensity)
        } else {
            let luma = VideoPixelFormatDescriptor.lumaCoefficients(
                for: pixelBuffer,
                inputColorSpace: grade.inputSpace
            )
            ycbcrToRGB = ColorScience.toFloat3x3(ColorScience.ycbcrToRGBMatrix(luma))
            let q = descriptor.quantization
            ycbcrParams0 = SIMD4<Float>(
                Float(q.codeScale),
                Float(q.lumaOffset),
                Float(q.lumaRange),
                Float(q.chromaOffset)
            )
            ycbcrParams1 = SIMD4<Float>(
                Float(q.chromaRange),
                Float(q.legalToCodeScale),
                Float(q.legalToCodeOffset),
                intensity
            )
        }

        let gamutMatrix = ColorScience.toFloat3x3(
            ColorScience.gamutMatrix(
                from: ColorScience.primaries(for: grade.inputSpace),
                to: ColorScience.primaries(for: grade.outputSpace)
            )
        )

        let lutDomainMinAndSize: SIMD4<Float>
        let lutDomainMax: SIMD4<Float>
        if let cachedLUT {
            lutDomainMinAndSize = SIMD4<Float>(
                cachedLUT.domainMin.x,
                cachedLUT.domainMin.y,
                cachedLUT.domainMin.z,
                Float(cachedLUT.dimension)
            )
            lutDomainMax = SIMD4<Float>(
                cachedLUT.domainMax.x,
                cachedLUT.domainMax.y,
                cachedLUT.domainMax.z,
                0
            )
        } else {
            lutDomainMinAndSize = SIMD4<Float>(0, 0, 0, 2)
            lutDomainMax = SIMD4<Float>(1, 1, 1, 0)
        }

        let p = grade.primary
        let primaryBasic0 = SIMD4<Float>(
            Float(p.exposure),
            Float(p.contrast / 100.0),
            Float(p.highlights / 100.0),
            Float(p.shadows / 100.0)
        )
        let primaryBasic1 = SIMD4<Float>(
            Float(p.temperature / 100.0),
            Float(p.tint / 100.0),
            Float(1.0 + p.saturation / 100.0),
            0
        )
        let primaryLift = SIMD4<Float>(Float(p.lift.red), Float(p.lift.green), Float(p.lift.blue), Float(p.lift.master))
        let primaryGamma = SIMD4<Float>(Float(p.gamma.red), Float(p.gamma.green), Float(p.gamma.blue), Float(p.gamma.master))
        let primaryGain = SIMD4<Float>(Float(p.gain.red), Float(p.gain.green), Float(p.gain.blue), Float(p.gain.master))

        return GradingUniforms(
            ycbcrToRGB: ycbcrToRGB,
            gamutMatrix: gamutMatrix,
            ycbcrParams0: ycbcrParams0,
            ycbcrParams1: ycbcrParams1,
            lutDomainMinAndSize: lutDomainMinAndSize,
            lutDomainMax: lutDomainMax,
            flags: flags.rawValue,
            rotationQuarterTurns: UInt32(orientation.quarterTurns),
            isMirrored: orientation.isMirrored ? 1 : 0,
            primaryBasic0: primaryBasic0,
            primaryBasic1: primaryBasic1,
            primaryLift: primaryLift,
            primaryGamma: primaryGamma,
            primaryGain: primaryGain,
            cropRect: SIMD4<Float>(
                Float(crop.minX),
                Float(crop.minY),
                Float(crop.width),
                Float(crop.height)
            )
        )
    }

    private func encodeGradingPass(
        commandBuffer: MTLCommandBuffer,
        lumaTexture: MTLTexture,
        chromaTexture: MTLTexture,
        outputTexture: MTLTexture,
        lutTexture: MTLTexture,
        uniforms: inout GradingUniforms
    ) {
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else { return }
        encoder.label = "Moving.VideoGrade"
        encoder.setComputePipelineState(shaderLibrary.gradingPipeline)
        encoder.setTexture(lumaTexture, index: 0)
        encoder.setTexture(chromaTexture, index: 1)
        encoder.setTexture(outputTexture, index: 2)
        encoder.setTexture(lutTexture, index: 3)
        encoder.setBytes(&uniforms, length: MemoryLayout<GradingUniforms>.stride, index: 0)

        let threadsPerGroup = MTLSize(
            width: Self.computeThreadgroupWidth,
            height: Self.computeThreadgroupHeight,
            depth: 1
        )
        let threadsPerGrid = MTLSize(
            width: outputTexture.width,
            height: outputTexture.height,
            depth: 1
        )
        encoder.dispatchThreads(threadsPerGrid, threadsPerThreadgroup: threadsPerGroup)
        encoder.endEncoding()
    }

    private func encodeDisplayPass(
        commandBuffer: MTLCommandBuffer,
        gradedTexture: MTLTexture,
        drawable: CAMetalDrawable,
        effectiveAspect: CGFloat,
        backgroundGray: Float
    ) {
        let renderPass = MTLRenderPassDescriptor()
        renderPass.colorAttachments[0].texture = drawable.texture
        renderPass.colorAttachments[0].loadAction = .clear
        renderPass.colorAttachments[0].clearColor = MTLClearColor(
            red: Double(backgroundGray),
            green: Double(backgroundGray),
            blue: Double(backgroundGray),
            alpha: 1.0
        )
        renderPass.colorAttachments[0].storeAction = .store

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPass) else {
            return
        }
        encoder.label = "Moving.VideoDisplay"
        encoder.setRenderPipelineState(shaderLibrary.displayPipeline)

        let drawableWidth = max(1, drawable.texture.width)
        let drawableHeight = max(1, drawable.texture.height)
        encoder.setViewport(
            MTLViewport(
                originX: 0,
                originY: 0,
                width: Double(drawableWidth),
                height: Double(drawableHeight),
                znear: 0.0,
                zfar: 1.0
            )
        )

        let containerSize = CGSize(width: drawableWidth, height: drawableHeight)
        let fittedRect = VideoViewportGeometry.aspectFitRect(
            in: containerSize,
            aspectRatio: effectiveAspect
        )
        let ndc = VideoViewportGeometry.ndcTransform(
            for: fittedRect,
            in: containerSize
        )

        var uniforms = ViewportDisplayUniforms(
            rectTransform: SIMD4<Float>(ndc.scaleX, ndc.scaleY, ndc.offsetX, ndc.offsetY),
            backgroundColor: SIMD4<Float>(backgroundGray, backgroundGray, backgroundGray, 1.0)
        )
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<ViewportDisplayUniforms>.stride, index: 0)
        encoder.setFragmentTexture(gradedTexture, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ViewportDisplayUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    private func encodeClearPasses(
        commandBuffer: MTLCommandBuffer,
        mainDrawable: CAMetalDrawable?,
        waveformDrawable: CAMetalDrawable?,
        waveformMode: WaveformDisplayMode,
        backgroundGray: Float
    ) {
        if let mainDrawable {
            let clearPass = MTLRenderPassDescriptor()
            clearPass.colorAttachments[0].texture = mainDrawable.texture
            clearPass.colorAttachments[0].loadAction = .clear
            clearPass.colorAttachments[0].clearColor = MTLClearColor(
                red: Double(backgroundGray),
                green: Double(backgroundGray),
                blue: Double(backgroundGray),
                alpha: 1.0
            )
            clearPass.colorAttachments[0].storeAction = .store
            if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: clearPass) {
                encoder.label = "Moving.MainClear"
                encoder.endEncoding()
            }
        }
        if let waveformDrawable {
            waveformEngine.encodeClearBins(commandBuffer: commandBuffer)
            waveformEngine.encodeDisplay(
                commandBuffer: commandBuffer,
                drawable: waveformDrawable,
                mode: waveformMode,
                samplesPerColumn: 1.0
            )
        }
    }

    private static func makeDummyChromaTexture(device: MTLDevice) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rg16Unorm,
            width: 1,
            height: 1,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: desc) else {
            throw VideoEngineError.pipelineCreationFailed("Unable to allocate dummy chroma texture.")
        }
        texture.label = "Moving.DummyChroma"
        var neutral: [UInt16] = [32768, 32768]
        texture.replace(
            region: MTLRegionMake2D(0, 0, 1, 1),
            mipmapLevel: 0,
            withBytes: &neutral,
            bytesPerRow: MemoryLayout<UInt16>.stride * 2
        )
        return texture
    }

    private static func makeDummyLUTTexture(device: MTLDevice) throws -> MTLTexture {
        let desc = MTLTextureDescriptor()
        desc.textureType = .type3D
        desc.pixelFormat = .rgba16Float
        desc.width = 1
        desc.height = 1
        desc.depth = 1
        desc.mipmapLevelCount = 1
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: desc) else {
            throw VideoEngineError.pipelineCreationFailed("Unable to allocate dummy 3D LUT texture.")
        }
        texture.label = "Moving.DummyLUT"
        var zeroAndAlpha: [UInt16] = [0, 0, 0, CubeLUTParser.floatToHalf(1.0)]
        texture.replace(
            region: MTLRegionMake3D(0, 0, 0, 1, 1, 1),
            mipmapLevel: 0,
            slice: 0,
            withBytes: &zeroAndAlpha,
            bytesPerRow: MemoryLayout<UInt16>.stride * 4,
            bytesPerImage: MemoryLayout<UInt16>.stride * 4
        )
        return texture
    }
}
