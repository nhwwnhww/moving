import CoreGraphics
import CoreImage
import Foundation
import Metal
import RawCore

public struct CanvasOverlayOptions: Sendable, Equatable {
    public var showHighlightClipping: Bool
    public var showShadowClipping: Bool
    public var rubylithMask: MaskLayer?
    public var maskBaseDirectory: URL?

    public init(
        showHighlightClipping: Bool = false,
        showShadowClipping: Bool = false,
        rubylithMask: MaskLayer? = nil,
        maskBaseDirectory: URL? = nil
    ) {
        self.showHighlightClipping = showHighlightClipping
        self.showShadowClipping = showShadowClipping
        self.rubylithMask = rubylithMask
        self.maskBaseDirectory = maskBaseDirectory
    }
}

public final class EditPipeline: @unchecked Sendable {
    private struct BaseTextureKey: Equatable {
        let scaleFactorBits: UInt64
        let builtInLensCorrection: Bool

        init(scaleFactor: Double, builtInLensCorrection: Bool) {
            self.scaleFactorBits = scaleFactor.bitPattern
            self.builtInLensCorrection = builtInLensCorrection
        }
    }

    private struct BakedBaseTexture {
        let key: BaseTextureKey
        let texture: MTLTexture?
        let image: CIImage
    }

    public let source: RawImageSource

    private let lock = NSLock()
    private var cachedPreviewBase: BakedBaseTexture?
    private var cachedFullBase: BakedBaseTexture?
    private var cachedHSL: (hsl: HSLAdjustments, cubeData: Data)?
    private var _baseTextureBakeCount: Int = 0

    internal var baseTextureBakeCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _baseTextureBakeCount
    }

    private static let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB)
        ?? CGColorSpaceCreateDeviceRGB()

    public init(source: RawImageSource) {
        self.source = source
    }

    /// Releases cached 1:1 full-resolution GPU textures while keeping smaller preview caches intact.
    public func evictFullResolutionCache() {
        lock.lock()
        cachedFullBase = nil
        lock.unlock()
        source.evictFullResolutionCache()
    }

    /// Releases all decoded linear RAW caches and GPU base textures on both the pipeline and underlying source.
    public func evictAllDecodedCaches() {
        lock.lock()
        cachedPreviewBase = nil
        cachedFullBase = nil
        lock.unlock()
        source.evictAllDecodedCaches()
    }

    /// Prewarms the persistent GPU base texture for lookahead prefetching without `CGImage` readback.
    public func prewarmBaseTexture(quality: RenderQuality, settings: EditSettings = .default) throws {
        let scaleFactor = computeScaleFactor(for: quality)
        let lensMatch = resolvedLensMatch(for: settings)
        let useBuiltInLensCorrection = source.mode == .nativeRAW
            && source.usesAppleCIRAW
            && settings.lensCorrection
            && (lensMatch?.profile.source == .builtInRAW)
        _ = try baseLinearImage(
            scaleFactor: scaleFactor,
            builtInLensCorrection: useBuiltInLensCorrection,
            quality: quality
        )
    }

    /// Final, cropped, display-ready image.
    public func render(_ settings: EditSettings, quality: RenderQuality) throws -> CIImage {
        let uncropped = try renderUncropped(settings, quality: quality)
        return Self.applyCropRect(uncropped, crop: settings.crop)
    }

    /// Zero-copy GPU display image with optional crop, Rubylith mask overlay, clipping warnings,
    /// and interactive drag fast-path (skips expensive spatial NR while dragging).
    public func renderForDisplay(
        _ settings: EditSettings,
        quality: RenderQuality,
        includeCrop: Bool = true,
        overlays: CanvasOverlayOptions = .init(),
        interactive: Bool = false
    ) throws -> CIImage {
        var image = try renderUncroppedInternal(settings, quality: quality, interactive: interactive)
        if includeCrop {
            image = Self.applyCropRect(image, crop: settings.crop)
        }
        if overlays.showHighlightClipping || overlays.showShadowClipping {
            image = ClippingOverlayRenderer.apply(
                to: image,
                showHighlights: overlays.showHighlightClipping,
                showShadows: overlays.showShadowClipping
            )
        }
        if let mask = overlays.rubylithMask {
            let overlayCrop: CropSettings = includeCrop
                ? settings.crop
                : CropSettings(
                    rect: CGRect(x: 0, y: 0, width: 1, height: 1),
                    angle: settings.crop.angle,
                    quarterTurns: settings.crop.quarterTurns,
                    flipHorizontal: settings.crop.flipHorizontal,
                    aspectRatio: settings.crop.aspectRatio
                )
            image = MaskOverlayRenderer.applyRubylith(
                to: image,
                mask: mask,
                crop: overlayCrop,
                baseDirectory: overlays.maskBaseDirectory
            )
        }
        return image
    }

    /// Full pipeline including geometry (quarterTurns, flip, straighten) except normalized crop rect.
    public func renderUncropped(_ settings: EditSettings, quality: RenderQuality) throws -> CIImage {
        try renderUncroppedInternal(settings, quality: quality, interactive: false)
    }

    private func renderUncroppedInternal(
        _ settings: EditSettings,
        quality: RenderQuality,
        interactive: Bool
    ) throws -> CIImage {
        let scaleFactor = computeScaleFactor(for: quality)
        let lensMatch = resolvedLensMatch(for: settings)
        let useBuiltInLensCorrection = source.mode == .nativeRAW
            && source.usesAppleCIRAW
            && settings.lensCorrection
            && (lensMatch?.profile.source == .builtInRAW)

        var image = try baseLinearImage(
            scaleFactor: scaleFactor,
            builtInLensCorrection: useBuiltInLensCorrection,
            quality: quality
        )

        // Normalize origin to (0, 0) cleanly if needed
        let rawExtent = image.extent
        if rawExtent.origin != .zero {
            image = image.transformed(
                by: CGAffineTransform(translationX: -rawExtent.origin.x, y: -rawExtent.origin.y)
            )
        }

        // GPU WB + Exposure + (LibRaw) Canon Standard filmic base curve for ALL modes
        image = applyWBAndExposure(image, settings: settings)
        if source.usesCanonFilmicBaseCurve {
            image = RawImageSource.applyCanonStandardFilmicCurve(image).cropped(to: image.extent)
        }

        // GPU Luminance NR & Sharpening (gated to nativeRAW so bitmap defaults stay identity)
        if source.mode == .nativeRAW {
            image = applyNativeDetailFilters(image, settings: settings, interactive: interactive)
        }

        // Optical Lens Correction (distortion, vignetting, chromatic aberration) before tone & local masks
        if settings.lensCorrection,
           let lensMatch,
           lensMatch.profile.source != .builtInRAW {
            image = LensCorrectionProcessor.apply(
                to: image,
                parameters: lensMatch.parameters,
                distortionAmount: settings.lensDistortionAmount,
                vignettingAmount: settings.lensVignettingAmount,
                removeChromaticAberration: settings.removeChromaticAberration
            )
        }

        // Highlights / Shadows
        image = applyHighlightsAndShadows(image, settings: settings)

        // Combined tone LUT (contrast / whites / blacks / positive highlights + ToneCurve)
        image = applyCombinedToneLUT(image, settings: settings)

        // Texture / Clarity / Dehaze
        image = applyPresence(image, settings: settings, scaleFactor: scaleFactor)

        // Vibrance & Saturation
        image = applyColorAdjustments(image, settings: settings)

        // HSL 3D LUT
        image = applyHSL(image, hsl: settings.hsl)

        // Vignette
        image = applyVignette(image, amount: settings.vignetteAmount)

        // Grain
        image = applyGrain(image, amount: settings.grainAmount)

        // Local AI Masks (applied in upright pre-crop coordinates)
        image = applyMasks(image, masks: settings.masks, scaleFactor: scaleFactor)

        // Geometry (quarterTurns, flip, straighten)
        image = Self.applyPreCropGeometry(image, crop: settings.crop)

        return image
    }

    // MARK: - Decode & Persistent GPU Texture Cache

    private func computeScaleFactor(for quality: RenderQuality) -> Double {
        switch quality {
        case .full:
            return 1.0
        case .preview(let maxPixelSize):
            let longEdge = max(source.nativeSize.width, source.nativeSize.height)
            if longEdge > 0 && maxPixelSize > 0 {
                return min(1.0, max(0.01, Double(maxPixelSize) / Double(longEdge)))
            }
            return 1.0
        }
    }

    private func resolvedLensMatch(for settings: EditSettings) -> ResolvedLensProfileMatch? {
        guard settings.lensCorrection else { return nil }
        return LensProfileManager.shared.resolveMatch(
            for: source.metadata,
            preferredProfileID: settings.lensProfileID,
            supportsBuiltInRAW: source.mode == .nativeRAW && source.usesAppleCIRAW
        )
    }

    private func baseLinearImage(
        scaleFactor: Double,
        builtInLensCorrection: Bool,
        quality: RenderQuality
    ) throws -> CIImage {
        let key = BaseTextureKey(
            scaleFactor: scaleFactor,
            builtInLensCorrection: builtInLensCorrection
        )

        lock.lock()
        switch quality {
        case .preview:
            if let cached = cachedPreviewBase, cached.key == key {
                lock.unlock()
                return cached.image
            }
        case .full:
            if let cached = cachedFullBase, cached.key == key {
                lock.unlock()
                return cached.image
            }
        }
        lock.unlock()

        let rawBase = try source.makeBaseLinearImage(
            scaleFactor: scaleFactor,
            applyBuiltInLensCorrection: builtInLensCorrection
        )

        let entry: BakedBaseTexture
        if let baked = RenderContext.shared.bakeToMTLTexture(rawBase) {
            entry = BakedBaseTexture(key: key, texture: baked.texture, image: baked.image)
        } else {
            entry = BakedBaseTexture(
                key: key,
                texture: nil,
                image: rawBase.insertingIntermediate(cache: true)
            )
        }

        lock.lock()
        defer { lock.unlock() }
        switch quality {
        case .preview:
            if let existing = cachedPreviewBase, existing.key == key {
                return existing.image
            }
            cachedPreviewBase = entry
            _baseTextureBakeCount += 1
        case .full:
            if let existing = cachedFullBase, existing.key == key {
                return existing.image
            }
            cachedFullBase = entry
            _baseTextureBakeCount += 1
        }
        return entry.image
    }

    // MARK: - Pipeline Stages

    private func applyWBAndExposure(_ image: CIImage, settings: EditSettings) -> CIImage {
        var current = image

        if settings.temperature != nil || settings.tint != nil {
            let baseTemp = source.asShotTemperature ?? (source.usesCanonFilmicBaseCurve ? 5500.0 : 6500.0)
            let baseTint = source.asShotTint ?? 0.0
            let targetTemp = settings.temperature ?? baseTemp
            let targetTint = settings.tint ?? baseTint

            if abs(targetTemp - baseTemp) > 1e-3 || abs(targetTint - baseTint) > 1e-3 {
                if let wb = CIFilter(name: "CITemperatureAndTint") {
                    wb.setValue(current, forKey: kCIInputImageKey)
                    wb.setValue(CIVector(x: targetTemp, y: targetTint), forKey: "inputNeutral")
                    wb.setValue(CIVector(x: baseTemp, y: baseTint), forKey: "inputTargetNeutral")
                    if let out = wb.outputImage {
                        current = out.cropped(to: current.extent)
                    }
                }
            }
        }

        let totalEV = source.baselineExposureEV + settings.exposure
        if abs(totalEV) > 1e-6 {
            if let exp = CIFilter(name: "CIExposureAdjust") {
                exp.setValue(current, forKey: kCIInputImageKey)
                exp.setValue(totalEV, forKey: kCIInputEVKey)
                if let out = exp.outputImage {
                    current = out.cropped(to: current.extent)
                }
            }
        }

        return current
    }

    private func applyNativeDetailFilters(
        _ image: CIImage,
        settings: EditSettings,
        interactive: Bool
    ) -> CIImage {
        var current = image
        let extent = current.extent

        let lumNR = settings.luminanceNoiseReduction / 100.0
        if !interactive, lumNR > 0.001, let nr = CIFilter(name: "CINoiseReduction") {
            nr.setValue(current, forKey: kCIInputImageKey)
            nr.setValue(min(0.08, max(0.0, lumNR) * 0.04), forKey: "inputNoiseLevel")
            nr.setValue(0.4, forKey: "inputSharpness")
            if let out = nr.outputImage {
                current = out.cropped(to: extent)
            }
        }

        let sharp = settings.sharpening / 150.0
        if sharp > 0.001, let sharpen = CIFilter(name: "CISharpenLuminance") {
            sharpen.setValue(current, forKey: kCIInputImageKey)
            sharpen.setValue(min(1.0, max(0.0, sharp)) * 0.6, forKey: kCIInputSharpnessKey)
            if let out = sharpen.outputImage {
                current = out.cropped(to: extent)
            }
        }

        return current
    }

    private func applyHighlightsAndShadows(_ image: CIImage, settings: EditSettings) -> CIImage {
        let needsShadow = abs(settings.shadows) > 1e-6
        let needsHighlightRecovery = settings.highlights < -1e-6
        guard needsShadow || needsHighlightRecovery else {
            return image
        }

        guard let filter = CIFilter(name: "CIHighlightShadowAdjust") else {
            return image
        }

        let shadowAmount = (settings.shadows / 100.0) * 0.85
        let highlightAmount = 1.0 + (min(0.0, settings.highlights) / 100.0) * 0.70

        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(shadowAmount, forKey: "inputShadowAmount")
        filter.setValue(highlightAmount, forKey: "inputHighlightAmount")
        return filter.outputImage?.cropped(to: image.extent) ?? image
    }

    private func applyCombinedToneLUT(_ image: CIImage, settings: EditSettings) -> CIImage {
        guard let curveData = ToneCurveLUT.buildCombinedCurveData(settings: settings) else {
            return image
        }
        guard let filter = CIFilter(name: "CIColorCurves") else {
            return image
        }
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(curveData, forKey: "inputCurvesData")
        filter.setValue(CIVector(x: 0.0, y: 1.0), forKey: "inputCurvesDomain")
        filter.setValue(Self.sRGBColorSpace, forKey: "inputColorSpace")
        return filter.outputImage?.cropped(to: image.extent) ?? image
    }

    private func applyPresence(_ image: CIImage, settings: EditSettings, scaleFactor: Double) -> CIImage {
        var current = image
        let extent = current.extent

        // Texture: small-radius detail
        if abs(settings.texture) > 1e-6 {
            let radius = max(0.5, 1.5 * scaleFactor)
            if settings.texture > 0 {
                current = applyUnsharpMask(current, extent: extent, radius: radius, intensity: (settings.texture / 100.0) * 0.65)
            } else {
                current = applySoftBlend(current, extent: extent, radius: radius, amount: (-settings.texture / 100.0) * 0.45)
            }
        }

        // Clarity: large-radius, low-intensity midtone contrast
        if abs(settings.clarity) > 1e-6 {
            let radius = max(2.0, 24.0 * scaleFactor)
            if settings.clarity > 0 {
                current = applyUnsharpMask(current, extent: extent, radius: radius, intensity: (settings.clarity / 100.0) * 0.45)
            } else {
                current = applySoftBlend(current, extent: extent, radius: radius, amount: (-settings.clarity / 100.0) * 0.40)
            }
        }

        // Dehaze: contrast + saturation approximation
        if abs(settings.dehaze) > 1e-6 {
            let d = settings.dehaze / 100.0
            if let controls = CIFilter(name: "CIColorControls") {
                controls.setValue(current, forKey: kCIInputImageKey)
                if d > 0 {
                    controls.setValue(1.0 + d * 0.32, forKey: kCIInputContrastKey)
                    controls.setValue(-d * 0.04, forKey: kCIInputBrightnessKey)
                    controls.setValue(1.0 + d * 0.22, forKey: kCIInputSaturationKey)
                } else {
                    controls.setValue(1.0 + d * 0.25, forKey: kCIInputContrastKey)
                    controls.setValue(-d * 0.08, forKey: kCIInputBrightnessKey)
                    controls.setValue(1.0 + d * 0.20, forKey: kCIInputSaturationKey)
                }
                if let out = controls.outputImage {
                    current = out.cropped(to: extent)
                }
            }
        }

        return current
    }

    private func applyUnsharpMask(_ image: CIImage, extent: CGRect, radius: Double, intensity: Double) -> CIImage {
        guard let filter = CIFilter(name: "CIUnsharpMask") else {
            return image
        }
        filter.setValue(image.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(radius, forKey: kCIInputRadiusKey)
        filter.setValue(intensity, forKey: kCIInputIntensityKey)
        return filter.outputImage?.cropped(to: extent) ?? image
    }

    private func applySoftBlend(_ image: CIImage, extent: CGRect, radius: Double, amount: Double) -> CIImage {
        guard let blur = CIFilter(name: "CIGaussianBlur") else {
            return image
        }
        blur.setValue(image.clampedToExtent(), forKey: kCIInputImageKey)
        blur.setValue(radius, forKey: kCIInputRadiusKey)
        guard let blurred = blur.outputImage?.cropped(to: extent) else {
            return image
        }

        guard let dissolve = CIFilter(name: "CIDissolveTransition") else {
            return image
        }
        dissolve.setValue(image, forKey: kCIInputImageKey)
        dissolve.setValue(blurred, forKey: kCIInputTargetImageKey)
        dissolve.setValue(min(1.0, max(0.0, amount)), forKey: kCIInputTimeKey)
        return dissolve.outputImage?.cropped(to: extent) ?? image
    }

    private func applyColorAdjustments(_ image: CIImage, settings: EditSettings) -> CIImage {
        var current = image
        let extent = current.extent

        if abs(settings.vibrance) > 1e-6, let filter = CIFilter(name: "CIVibrance") {
            filter.setValue(current, forKey: kCIInputImageKey)
            filter.setValue(settings.vibrance / 100.0, forKey: "inputAmount")
            if let out = filter.outputImage {
                current = out.cropped(to: extent)
            }
        }

        if abs(settings.saturation) > 1e-6, let filter = CIFilter(name: "CIColorControls") {
            filter.setValue(current, forKey: kCIInputImageKey)
            filter.setValue(max(0.0, 1.0 + settings.saturation / 100.0), forKey: kCIInputSaturationKey)
            filter.setValue(0.0, forKey: kCIInputBrightnessKey)
            filter.setValue(1.0, forKey: kCIInputContrastKey)
            if let out = filter.outputImage {
                current = out.cropped(to: extent)
            }
        }

        return current
    }

    private func applyHSL(_ image: CIImage, hsl: HSLAdjustments) -> CIImage {
        guard !hsl.isIdentity else {
            return image
        }

        let cubeData: Data
        lock.lock()
        if let cached = cachedHSL, cached.hsl == hsl {
            cubeData = cached.cubeData
            lock.unlock()
        } else {
            lock.unlock()
            let built = HSLCubeLUT.buildCubeData(for: hsl)
            lock.lock()
            cachedHSL = (hsl, built)
            lock.unlock()
            cubeData = built
        }

        guard let filter = CIFilter(name: "CIColorCubeWithColorSpace") else {
            return image
        }
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(HSLCubeLUT.dimension, forKey: "inputCubeDimension")
        filter.setValue(cubeData, forKey: "inputCubeData")
        filter.setValue(Self.sRGBColorSpace, forKey: "inputColorSpace")
        return filter.outputImage?.cropped(to: image.extent) ?? image
    }

    private func applyVignette(_ image: CIImage, amount: Double) -> CIImage {
        guard abs(amount) > 1e-6, let filter = CIFilter(name: "CIVignette") else {
            return image
        }
        // Negative Lightroom vignette darkens corners (+CIVignette intensity); positive brightens (-CIVignette intensity)
        let intensity = -(amount / 100.0) * 1.5
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(intensity, forKey: kCIInputIntensityKey)
        filter.setValue(1.1, forKey: kCIInputRadiusKey)
        return filter.outputImage?.cropped(to: image.extent) ?? image
    }

    private func applyGrain(_ image: CIImage, amount: Double) -> CIImage {
        guard amount > 1e-6 else {
            return image
        }
        let extent = image.extent
        guard let noiseGen = CIFilter(name: "CIRandomGenerator"),
              let noise = noiseGen.outputImage?.cropped(to: extent) else {
            return image
        }

        // Convert to monochrome centered at 0.5 for soft light compositing
        let strength = (amount / 100.0) * 0.22
        guard let mono = CIFilter(name: "CIColorControls") else {
            return image
        }
        mono.setValue(noise, forKey: kCIInputImageKey)
        mono.setValue(0.0, forKey: kCIInputSaturationKey)
        mono.setValue(0.0, forKey: kCIInputBrightnessKey)
        mono.setValue(1.0, forKey: kCIInputContrastKey)
        guard let grayNoise = mono.outputImage else {
            return image
        }

        guard let matrix = CIFilter(name: "CIColorMatrix") else {
            return image
        }
        let bias = 0.5 * (1.0 - strength)
        matrix.setValue(grayNoise, forKey: kCIInputImageKey)
        matrix.setValue(CIVector(x: strength, y: 0, z: 0, w: 0), forKey: "inputRVector")
        matrix.setValue(CIVector(x: 0, y: strength, z: 0, w: 0), forKey: "inputGVector")
        matrix.setValue(CIVector(x: 0, y: 0, z: strength, w: 0), forKey: "inputBVector")
        matrix.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
        matrix.setValue(CIVector(x: bias, y: bias, z: bias, w: 0), forKey: "inputBiasVector")
        guard let scaledNoise = matrix.outputImage?.cropped(to: extent) else {
            return image
        }

        guard let blend = CIFilter(name: "CISoftLightBlendMode") else {
            return image
        }
        blend.setValue(scaledNoise, forKey: kCIInputImageKey)
        blend.setValue(image, forKey: kCIInputBackgroundImageKey)
        return blend.outputImage?.cropped(to: extent) ?? image
    }

    // MARK: - Local AI Masks

    private func applyMasks(_ image: CIImage, masks: [MaskLayer], scaleFactor: Double) -> CIImage {
        guard !masks.isEmpty else { return image }
        let extent = image.extent
        guard !extent.isEmpty else { return image }

        var current = image
        for mask in masks {
            guard mask.isEnabled,
                  !mask.adjustments.isDefault,
                  mask.opacity > 0.001,
                  let rawMask = MaskStore.loadMaskCIImage(forKey: mask.maskCacheKey) else {
                continue
            }

            let preparedMask = MaskOverlayRenderer.preparedMask(
                rawMask,
                targetExtent: extent,
                isInverted: mask.isInverted,
                feather: mask.feather,
                opacity: mask.opacity,
                scaleFactor: scaleFactor
            )

            let adjusted = applyLocalAdjustments(
                to: current,
                adjustments: mask.adjustments,
                scaleFactor: scaleFactor
            )

            guard let blend = CIFilter(name: "CIBlendWithMask") else { continue }
            blend.setValue(adjusted, forKey: kCIInputImageKey)
            blend.setValue(current, forKey: kCIInputBackgroundImageKey)
            blend.setValue(preparedMask, forKey: kCIInputMaskImageKey)
            if let out = blend.outputImage {
                current = out.cropped(to: extent)
            }
        }
        return current
    }

    private func applyLocalAdjustments(
        to image: CIImage,
        adjustments: LocalAdjustments,
        scaleFactor: Double
    ) -> CIImage {
        var current = image
        let extent = current.extent

        if abs(adjustments.temperature) > 1e-3 || abs(adjustments.tint) > 1e-3,
           let wb = CIFilter(name: "CITemperatureAndTint") {
            let targetTemp = 6500.0 + adjustments.temperature * 25.0
            let targetTint = adjustments.tint * 0.8
            wb.setValue(current, forKey: kCIInputImageKey)
            wb.setValue(CIVector(x: targetTemp, y: targetTint), forKey: "inputNeutral")
            wb.setValue(CIVector(x: 6500.0, y: 0.0), forKey: "inputTargetNeutral")
            if let out = wb.outputImage {
                current = out.cropped(to: extent)
            }
        }

        if abs(adjustments.exposure) > 1e-6,
           let exp = CIFilter(name: "CIExposureAdjust") {
            exp.setValue(current, forKey: kCIInputImageKey)
            exp.setValue(adjustments.exposure, forKey: kCIInputEVKey)
            if let out = exp.outputImage {
                current = out.cropped(to: extent)
            }
        }

        var localSettings = EditSettings.default
        localSettings.highlights = adjustments.highlights
        localSettings.shadows = adjustments.shadows
        localSettings.contrast = adjustments.contrast
        localSettings.whites = adjustments.whites
        localSettings.blacks = adjustments.blacks
        localSettings.clarity = adjustments.clarity
        localSettings.saturation = adjustments.saturation

        current = applyHighlightsAndShadows(current, settings: localSettings)
        current = applyCombinedToneLUT(current, settings: localSettings)
        current = applyPresence(current, settings: localSettings, scaleFactor: scaleFactor)
        current = applyColorAdjustments(current, settings: localSettings)
        return current
    }

    // MARK: - Geometry

    internal static func applyPreCropGeometry(_ image: CIImage, crop: CropSettings) -> CIImage {
        guard crop.hasTransformGeometry else {
            return image
        }

        var current = image
        var w = current.extent.width
        var h = current.extent.height

        // 1. Quarter turns (clockwise in visual Y-down coordinates -> negative rotation in CoreImage Y-up)
        let turns = ((crop.quarterTurns % 4) + 4) % 4
        if turns != 0 {
            let transform: CGAffineTransform
            switch turns {
            case 1:
                // 90° CW: (x, y) -> (y, w - x)
                transform = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w)
                swap(&w, &h)
            case 2:
                // 180°: (x, y) -> (w - x, h - y)
                transform = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
            case 3:
                // 270° CW (90° CCW): (x, y) -> (h - y, x)
                transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0)
                swap(&w, &h)
            default:
                transform = .identity
            }
            current = current
                .transformed(by: transform)
                .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        }

        // 2. Horizontal flip
        if crop.flipHorizontal {
            let flip = CGAffineTransform(scaleX: -1, y: 1).translatedBy(x: -w, y: 0)
            current = current
                .transformed(by: flip)
                .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        }

        // 3. Straighten angle (in degrees, clockwise positive)
        if abs(crop.angle) > 1e-6 {
            let radians = -crop.angle * Double.pi / 180.0
            let cx = w * 0.5
            let cy = h * 0.5
            let rot = CGAffineTransform(translationX: cx, y: cy)
                .rotated(by: radians)
                .translatedBy(x: -cx, y: -cy)
            current = current.transformed(by: rot)

            // Largest axis-aligned inscribed rectangle preserving aspect ratio so corners never clip to black
            let absTheta = abs(radians)
            let cosT = cos(absTheta)
            let sinT = sin(absTheta)
            let scaleW = w / (w * cosT + h * sinT)
            let scaleH = h / (w * sinT + h * cosT)
            let s = min(scaleW, scaleH)

            let inscribedW = max(1.0, (w * s).rounded(.down))
            let inscribedH = max(1.0, (h * s).rounded(.down))
            let minX = (cx - inscribedW * 0.5).rounded()
            let minY = (cy - inscribedH * 0.5).rounded()

            let cropBox = CGRect(x: minX, y: minY, width: inscribedW, height: inscribedH)
            current = current
                .cropped(to: cropBox)
                .transformed(by: CGAffineTransform(translationX: -minX, y: -minY))
        }

        return current
    }

    internal static func applyCropRect(_ image: CIImage, crop: CropSettings) -> CIImage {
        guard !crop.isIdentityRect else {
            return image
        }

        let extent = image.extent
        let w = extent.width
        let h = extent.height
        guard w > 0, h > 0 else {
            return image
        }

        let nx = min(1.0, max(0.0, crop.rect.origin.x))
        let ny = min(1.0, max(0.0, crop.rect.origin.y))
        let nw = min(1.0 - nx, max(0.0, crop.rect.size.width))
        let nh = min(1.0 - ny, max(0.0, crop.rect.size.height))

        let pxW = max(1.0, (nw * w).rounded())
        let pxH = max(1.0, (nh * h).rounded())
        let pxX = min(w - pxW, max(0.0, (nx * w).rounded()))
        // Convert top-left normalized Y to CoreImage bottom-left Y
        let pxY = min(h - pxH, max(0.0, ((1.0 - ny - nh) * h).rounded()))

        let rect = CGRect(x: extent.origin.x + pxX, y: extent.origin.y + pxY, width: pxW, height: pxH)
        return image
            .cropped(to: rect)
            .transformed(by: CGAffineTransform(translationX: -rect.origin.x, y: -rect.origin.y))
    }
}
