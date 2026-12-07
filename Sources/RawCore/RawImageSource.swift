import Foundation
import CoreImage
import CoreGraphics
import ImageIO

public final class RawImageSource: @unchecked Sendable {
    private enum DecodeBackend {
        case appleCIRAW
        case libRaw
        case embeddedPreview
        case bitmap
    }

    public let url: URL
    public let metadata: PhotoMetadata
    public let mode: DecodeMode
    public let asShotTemperature: Double?
    public let asShotTint: Double?
    public let orientation: CGImagePropertyOrientation
    public let nativeDecodeFailureReason: String?

    private let backend: DecodeBackend
    private let libRawBaselineEV: Double
    private let embeddedJPEGData: Data?
    private let libRawCacheLock = NSLock()
    private var cachedHalfLibRawImage: CIImage?
    private var cachedFullLibRawImage: CIImage?
    private var cachedLibRawScaledPreview: (halfSize: Bool, targetWidth: Int, image: CIImage)?

    public var nativeSize: CGSize {
        CGSize(width: metadata.pixelWidth, height: metadata.pixelHeight)
    }

    public var usesAppleCIRAW: Bool {
        backend == .appleCIRAW
    }

    public var baselineExposureEV: Double {
        libRawBaselineEV
    }

    public var usesCanonFilmicBaseCurve: Bool {
        backend == .libRaw
    }

    public init(url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw RawDecodeError.fileNotFound
        }
        guard SupportedFormats.isSupported(url) else {
            throw RawDecodeError.unsupportedFormat(url.pathExtension)
        }

        self.url = url
        let ext = url.pathExtension.lowercased()
        var extractedMeta = MetadataExtractor.extract(fromURL: url) ?? PhotoMetadata()

        let urlOrientation = MetadataExtractor.extractOrientation(fromURL: url)
        let cr3Orientation = (ext == "cr3") ? CR3Container.orientation(from: url) : nil
        var resolvedOrientationInt: Int
        if ext == "cr3" {
            if let cr3 = cr3Orientation, cr3 != 1 {
                resolvedOrientationInt = cr3
            } else if let urlO = urlOrientation, urlO != 1 {
                resolvedOrientationInt = urlO
            } else {
                resolvedOrientationInt = cr3Orientation ?? urlOrientation ?? 1
            }
        } else {
            resolvedOrientationInt = urlOrientation ?? 1
        }
        let resolvedOrientation = CGImagePropertyOrientation(rawValue: UInt32(resolvedOrientationInt)) ?? .up

        if SupportedFormats.rawExtensions.contains(ext) {
            let rawFilter = CIRAWFilter(imageURL: url)
            let rawOutput = rawFilter?.outputImage
            if let output = rawOutput,
               !output.extent.isEmpty,
               output.extent.width.isFinite,
               output.extent.height.isFinite,
               let rawFilter {
                self.mode = .nativeRAW
                self.backend = .appleCIRAW
                self.libRawBaselineEV = 0.0
                self.orientation = resolvedOrientation
                self.asShotTemperature = Double(rawFilter.neutralTemperature)
                self.asShotTint = Double(rawFilter.neutralTint)
                self.nativeDecodeFailureReason = nil
                self.embeddedJPEGData = nil
                if output.extent.width > 0 && output.extent.height > 0 {
                    extractedMeta.pixelWidth = Int(output.extent.width.rounded())
                    extractedMeta.pixelHeight = Int(output.extent.height.rounded())
                }
                self.metadata = extractedMeta
                return
            }

            if let probe = LibRawDecoder.probe(url: url) {
                self.mode = .nativeRAW
                self.backend = .libRaw
                self.orientation = (resolvedOrientation == .up && probe.orientation != .up)
                    ? probe.orientation
                    : resolvedOrientation
                self.nativeDecodeFailureReason = nil
                self.embeddedJPEGData = nil

                if let rawFilter {
                    let filterTemp = Double(rawFilter.neutralTemperature)
                    let filterTint = Double(rawFilter.neutralTint)
                    if filterTemp > 0 && filterTemp.isFinite && filterTint.isFinite {
                        self.asShotTemperature = filterTemp
                        self.asShotTint = filterTint
                    } else {
                        self.asShotTemperature = 5500.0
                        self.asShotTint = 0.0
                    }
                } else {
                    self.asShotTemperature = 5500.0
                    self.asShotTint = 0.0
                }

                let probeMeta = PhotoMetadata(
                    cameraMake: probe.cameraMake,
                    cameraModel: probe.cameraModel,
                    lensModel: probe.lensModel,
                    iso: probe.iso,
                    exposureTime: probe.exposureTime,
                    fNumber: probe.fNumber,
                    focalLength: probe.focalLength,
                    captureDate: probe.captureDate,
                    pixelWidth: probe.pixelWidth,
                    pixelHeight: probe.pixelHeight
                )
                var merged = extractedMeta.mergingMissing(from: probeMeta)
                merged.pixelWidth = probe.pixelWidth
                merged.pixelHeight = probe.pixelHeight
                let isCanon = (merged.cameraMake ?? "").localizedCaseInsensitiveContains("canon")
                    || (merged.cameraModel ?? "").localizedCaseInsensitiveContains("canon")
                self.libRawBaselineEV = probe.wbHeadroomEV + (isCanon ? 1.15 : 0.85)
                self.metadata = merged
                return
            }

            self.orientation = resolvedOrientation

            let failureStep: String
            if rawFilter == nil {
                failureStep = "CIRAWFilter(imageURL:) returned nil"
            } else if rawOutput == nil {
                failureStep = "CIRAWFilter.outputImage was nil"
            } else {
                failureStep = "CIRAWFilter.outputImage had invalid extent \(rawOutput!.extent)"
            }

            // Fallback for RAW formats not supported by CIRAWFilter (e.g. newer CR3/CR2)
            if ext == "cr3" {
                let jpegData: Data
                do {
                    jpegData = try CR3Container.extractLargestJPEG(from: url)
                } catch {
                    Self.logNativeDecodeFailure(
                        step: failureStep,
                        cameraModel: extractedMeta.cameraModel,
                        urlOrientation: urlOrientation,
                        cr3Orientation: cr3Orientation,
                        resolvedOrientation: resolvedOrientationInt
                    )
                    throw error
                }
                guard let jpegSource = CGImageSourceCreateWithData(jpegData as CFData, nil),
                      CGImageSourceGetCount(jpegSource) > 0 else {
                    Self.logNativeDecodeFailure(
                        step: failureStep,
                        cameraModel: extractedMeta.cameraModel,
                        urlOrientation: urlOrientation,
                        cr3Orientation: cr3Orientation,
                        resolvedOrientation: resolvedOrientationInt
                    )
                    throw RawDecodeError.decodeFailed("Embedded CR3 preview could not be decoded")
                }

                let jpegOwnOrientation = MetadataExtractor.extractOrientation(fromSource: jpegSource) ?? 1
                if let jpegMeta = MetadataExtractor.extract(fromSource: jpegSource) {
                    var merged = extractedMeta.mergingMissing(from: jpegMeta)
                    if jpegMeta.pixelWidth > 0 && jpegMeta.pixelHeight > 0 {
                        var w = jpegMeta.pixelWidth
                        var h = jpegMeta.pixelHeight
                        if jpegOwnOrientation == 1 && (5...8).contains(Int(resolvedOrientation.rawValue)) {
                            swap(&w, &h)
                        }
                        merged.pixelWidth = w
                        merged.pixelHeight = h
                    }
                    extractedMeta = merged
                }

                guard extractedMeta.pixelWidth > 0 && extractedMeta.pixelHeight > 0 else {
                    Self.logNativeDecodeFailure(
                        step: failureStep,
                        cameraModel: extractedMeta.cameraModel,
                        urlOrientation: urlOrientation,
                        cr3Orientation: cr3Orientation,
                        resolvedOrientation: resolvedOrientationInt
                    )
                    throw RawDecodeError.decodeFailed("Embedded CR3 preview has invalid dimensions")
                }

                self.nativeDecodeFailureReason = Self.logNativeDecodeFailure(
                    step: failureStep,
                    cameraModel: extractedMeta.cameraModel,
                    urlOrientation: urlOrientation,
                    cr3Orientation: cr3Orientation,
                    resolvedOrientation: resolvedOrientationInt
                )
                self.mode = .embeddedPreview
                self.backend = .embeddedPreview
                self.libRawBaselineEV = 0.0
                self.asShotTemperature = nil
                self.asShotTint = nil
                self.embeddedJPEGData = jpegData
                self.metadata = extractedMeta
                return
            }

            if let cgSource = CGImageSourceCreateWithURL(url as CFURL, nil),
               let previewImage = Self.createThumbnail(from: cgSource, maxPixelSize: nil),
               previewImage.width > 0 && previewImage.height > 0 {
                let sourceOwnOrientation = MetadataExtractor.extractOrientation(fromSource: cgSource) ?? 1
                if extractedMeta.pixelWidth == 0 || extractedMeta.pixelHeight == 0 {
                    var w = previewImage.width
                    var h = previewImage.height
                    if sourceOwnOrientation == 1 && (5...8).contains(Int(resolvedOrientation.rawValue)) {
                        swap(&w, &h)
                    }
                    extractedMeta.pixelWidth = w
                    extractedMeta.pixelHeight = h
                }
                self.nativeDecodeFailureReason = Self.logNativeDecodeFailure(
                    step: failureStep,
                    cameraModel: extractedMeta.cameraModel,
                    urlOrientation: urlOrientation,
                    cr3Orientation: cr3Orientation,
                    resolvedOrientation: resolvedOrientationInt
                )
                self.mode = .embeddedPreview
                self.backend = .embeddedPreview
                self.libRawBaselineEV = 0.0
                self.asShotTemperature = nil
                self.asShotTint = nil
                self.embeddedJPEGData = nil
                self.metadata = extractedMeta
                return
            }

            Self.logNativeDecodeFailure(
                step: failureStep,
                cameraModel: extractedMeta.cameraModel,
                urlOrientation: urlOrientation,
                cr3Orientation: cr3Orientation,
                resolvedOrientation: resolvedOrientationInt
            )
            throw RawDecodeError.decodeFailed("Camera RAW format '\(ext)' is not supported by macOS RAW engine and has no embedded preview")
        }

        // Standard bitmap formats (jpg, jpeg, heic, tif, tiff, png)
        guard let cgSource = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(cgSource) > 0 else {
            throw RawDecodeError.decodeFailed("Unable to open image file")
        }
        if let sourceMeta = MetadataExtractor.extract(fromSource: cgSource) {
            extractedMeta = extractedMeta.mergingMissing(from: sourceMeta)
        }
        guard extractedMeta.pixelWidth > 0 && extractedMeta.pixelHeight > 0 else {
            throw RawDecodeError.decodeFailed("Image has invalid dimensions")
        }

        self.orientation = resolvedOrientation
        self.mode = .bitmap
        self.backend = .bitmap
        self.libRawBaselineEV = 0.0
        self.asShotTemperature = nil
        self.asShotTint = nil
        self.nativeDecodeFailureReason = nil
        self.embeddedJPEGData = nil
        self.metadata = extractedMeta
    }

    @discardableResult
    private static func logNativeDecodeFailure(
        step: String,
        cameraModel: String?,
        urlOrientation: Int?,
        cr3Orientation: Int?,
        resolvedOrientation: Int
    ) -> String {
        let modelLabel = cameraModel ?? "unknown"
        let inSupported = cameraModel.map { SupportedFormats.nativeRAWSupported(cameraModel: $0) } ?? false
        let urlLabel = urlOrientation.map(String.init) ?? "nil"
        let cr3Label = cr3Orientation.map(String.init) ?? "nil"
        let reason = "\(step) (cameraModel=\(modelLabel), inSupportedCameraModels=\(inSupported), urlOrientation=\(urlLabel), cr3Orientation=\(cr3Label), resolvedOrientation=\(resolvedOrientation))"
        NSLog("RawLab: native RAW decode failed: %@", reason)
        return reason
    }

    /// Decodes a slider-independent neutral linear base image at `scaleFactor`, suitable for
    /// one-time baking into a persistent GPU `MTLTexture` so WB/Exposure/NR/Sharpening run purely on GPU.
    public func makeBaseLinearImage(
        scaleFactor: Double,
        applyBuiltInLensCorrection: Bool = false
    ) throws -> CIImage {
        let clampedScale = max(0.01, min(1.0, scaleFactor))

        switch backend {
        case .appleCIRAW:
            guard let filter = CIRAWFilter(imageURL: url) else {
                throw RawDecodeError.decodeFailed("CIRAWFilter failed to initialize")
            }
            filter.exposure = 0.0
            filter.luminanceNoiseReductionAmount = 0.0
            filter.colorNoiseReductionAmount = 0.0
            filter.sharpnessAmount = 0.0
            filter.isLensCorrectionEnabled = applyBuiltInLensCorrection
            filter.scaleFactor = Float(clampedScale)
            filter.isDraftModeEnabled = false

            guard let output = filter.outputImage else {
                throw RawDecodeError.decodeFailed("CIRAWFilter returned nil outputImage")
            }
            return Self.normalizedOrigin(output)

        case .libRaw:
            let image = try cachedOrDecodeLibRawScaled(scaleFactor: clampedScale)
            return Self.normalizedOrigin(image)

        case .embeddedPreview:
            var image = try decodeEmbeddedPreviewCIImage()
            image = Self.normalizedOrigin(image)
            if clampedScale < 1.0 {
                image = Self.scaled(image, by: clampedScale)
            }
            return image

        case .bitmap:
            guard var image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else {
                throw RawDecodeError.decodeFailed("Failed to create CIImage from bitmap file")
            }
            image = Self.normalizedOrigin(image)
            if clampedScale < 1.0 {
                image = Self.scaled(image, by: clampedScale)
            }
            return image
        }
    }

    private func decodeEmbeddedPreviewCIImage() throws -> CIImage {
        if let jpegData = embeddedJPEGData {
            guard let decoded = CIImage(data: jpegData, options: [.applyOrientationProperty: true]) else {
                throw RawDecodeError.decodeFailed("Failed to create CIImage from embedded preview")
            }
            let jpegOwnOrientation = MetadataExtractor.extractOrientation(fromData: jpegData) ?? 1
            if jpegOwnOrientation == 1 && orientation != .up {
                return decoded.oriented(orientation)
            }
            return decoded
        } else if let cgSource = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let result = Self.createThumbnailInfo(from: cgSource, maxPixelSize: nil) {
            let sourceOwnOrientation = MetadataExtractor.extractOrientation(fromSource: cgSource) ?? 1
            let decoded = CIImage(cgImage: result.image)
            if sourceOwnOrientation == 1 && orientation != .up {
                return decoded.oriented(orientation)
            } else if !result.transformApplied && sourceOwnOrientation != 1,
                      let cgOrient = CGImagePropertyOrientation(rawValue: UInt32(sourceOwnOrientation)) {
                return decoded.oriented(cgOrient)
            }
            return decoded
        }
        throw RawDecodeError.decodeFailed("No embedded preview available")
    }

    /// Upright, scene-referred (linear working space) image. Thread-safe.
    /// In non-native modes, WB/NR/sharpness fields are ignored (EditEngine handles them).
    public func makeImage(options: RawDecodeOptions) throws -> CIImage {
        let clampedScale = max(0.01, min(1.0, options.scaleFactor))

        switch backend {
        case .appleCIRAW:
            guard let filter = CIRAWFilter(imageURL: url) else {
                throw RawDecodeError.decodeFailed("CIRAWFilter failed to initialize")
            }
            if let temp = options.temperature {
                filter.neutralTemperature = Float(temp)
            }
            if let tint = options.tint {
                filter.neutralTint = Float(tint)
            }
            filter.exposure = Float(options.exposure)
            if let lumNR = options.luminanceNoiseReduction {
                filter.luminanceNoiseReductionAmount = Float(max(0.0, min(1.0, lumNR)))
            }
            if let colorNR = options.colorNoiseReduction {
                filter.colorNoiseReductionAmount = Float(max(0.0, min(1.0, colorNR)))
            }
            if let sharp = options.sharpness {
                filter.sharpnessAmount = Float(max(0.0, min(1.0, sharp)))
            }
            filter.isLensCorrectionEnabled = options.lensCorrection
            filter.scaleFactor = Float(clampedScale)
            filter.isDraftModeEnabled = options.draft

            guard let output = filter.outputImage else {
                throw RawDecodeError.decodeFailed("CIRAWFilter returned nil outputImage")
            }
            return Self.normalizedOrigin(output)

        case .libRaw:
            var image = try cachedOrDecodeLibRawScaled(scaleFactor: clampedScale)

            if options.temperature != nil || options.tint != nil {
                let baseTemp = asShotTemperature ?? 5500.0
                let baseTint = asShotTint ?? 0.0
                let targetTemp = options.temperature ?? baseTemp
                let targetTint = options.tint ?? baseTint
                if abs(targetTemp - baseTemp) > 0.5 || abs(targetTint - baseTint) > 0.5,
                   let wb = CIFilter(name: "CITemperatureAndTint") {
                    wb.setValue(image, forKey: kCIInputImageKey)
                    wb.setValue(CIVector(x: targetTemp, y: targetTint), forKey: "inputNeutral")
                    wb.setValue(CIVector(x: baseTemp, y: baseTint), forKey: "inputTargetNeutral")
                    if let out = wb.outputImage {
                        image = out.cropped(to: image.extent)
                    }
                }
            }

            let totalEV = libRawBaselineEV + options.exposure
            if abs(totalEV) > 1e-6 {
                image = Self.exposureAdjusted(image, ev: totalEV)
            }

            image = Self.applyCanonStandardFilmicCurve(image)

            if !options.draft,
               let lumNR = options.luminanceNoiseReduction, lumNR > 0.001,
               let nr = CIFilter(name: "CINoiseReduction") {
                nr.setValue(image, forKey: kCIInputImageKey)
                nr.setValue(min(0.08, max(0.0, lumNR) * 0.04), forKey: "inputNoiseLevel")
                nr.setValue(0.4, forKey: "inputSharpness")
                if let out = nr.outputImage {
                    image = out.cropped(to: image.extent)
                }
            }

            if let sharp = options.sharpness, sharp > 0.001,
               let sharpen = CIFilter(name: "CISharpenLuminance") {
                sharpen.setValue(image, forKey: kCIInputImageKey)
                sharpen.setValue(min(1.0, max(0.0, sharp)) * 0.6, forKey: kCIInputSharpnessKey)
                if let out = sharpen.outputImage {
                    image = out.cropped(to: image.extent)
                }
            }

            return Self.normalizedOrigin(image)

        case .embeddedPreview:
            var image: CIImage
            if let jpegData = embeddedJPEGData {
                guard let decoded = CIImage(data: jpegData, options: [.applyOrientationProperty: true]) else {
                    throw RawDecodeError.decodeFailed("Failed to create CIImage from embedded preview")
                }
                let jpegOwnOrientation = MetadataExtractor.extractOrientation(fromData: jpegData) ?? 1
                if jpegOwnOrientation == 1 && orientation != .up {
                    image = decoded.oriented(orientation)
                } else {
                    image = decoded
                }
            } else if let cgSource = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let result = Self.createThumbnailInfo(from: cgSource, maxPixelSize: nil) {
                let sourceOwnOrientation = MetadataExtractor.extractOrientation(fromSource: cgSource) ?? 1
                let decoded = CIImage(cgImage: result.image)
                if sourceOwnOrientation == 1 && orientation != .up {
                    image = decoded.oriented(orientation)
                } else if !result.transformApplied && sourceOwnOrientation != 1,
                          let cgOrient = CGImagePropertyOrientation(rawValue: UInt32(sourceOwnOrientation)) {
                    image = decoded.oriented(cgOrient)
                } else {
                    image = decoded
                }
            } else {
                throw RawDecodeError.decodeFailed("No embedded preview available")
            }

            image = Self.normalizedOrigin(image)
            if clampedScale < 1.0 {
                image = Self.scaled(image, by: clampedScale)
            }
            if options.exposure != 0 {
                image = Self.exposureAdjusted(image, ev: options.exposure)
            }
            return image

        case .bitmap:
            guard var image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else {
                throw RawDecodeError.decodeFailed("Failed to create CIImage from bitmap file")
            }
            image = Self.normalizedOrigin(image)
            if clampedScale < 1.0 {
                image = Self.scaled(image, by: clampedScale)
            }
            if options.exposure != 0 {
                image = Self.exposureAdjusted(image, ev: options.exposure)
            }
            return image
        }
    }

    public func embeddedPreview(maxPixelSize: Int?) -> CGImage? {
        if let jpegData = embeddedJPEGData,
           let source = CGImageSourceCreateWithData(jpegData as CFData, nil),
           let result = Self.createThumbnailInfo(from: source, maxPixelSize: maxPixelSize) {
            let jpegOwnOrientation = MetadataExtractor.extractOrientation(fromSource: source) ?? 1
            if jpegOwnOrientation == 1 && orientation != .up {
                return CGImageOrientationHelper.oriented(result.image, orientation: orientation)
            }
            if !result.transformApplied && jpegOwnOrientation != 1,
               let cgOrient = CGImagePropertyOrientation(rawValue: UInt32(jpegOwnOrientation)) {
                return CGImageOrientationHelper.oriented(result.image, orientation: cgOrient)
            }
            return result.image
        }

        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let result = Self.createThumbnailInfo(from: source, maxPixelSize: maxPixelSize) {
            let sourceOwnOrientation = MetadataExtractor.extractOrientation(fromSource: source) ?? 1
            if sourceOwnOrientation == 1 && orientation != .up {
                let needsAxisSwap = (5...8).contains(Int(orientation.rawValue))
                if !needsAxisSwap || result.image.width >= result.image.height {
                    return CGImageOrientationHelper.oriented(result.image, orientation: orientation)
                }
            }
            if !result.transformApplied && sourceOwnOrientation != 1,
               let cgOrient = CGImagePropertyOrientation(rawValue: UInt32(sourceOwnOrientation)) {
                return CGImageOrientationHelper.oriented(result.image, orientation: cgOrient)
            }
            return result.image
        }

        if url.pathExtension.lowercased() == "cr3",
           let jpegData = try? CR3Container.extractLargestJPEG(from: url),
           let source = CGImageSourceCreateWithData(jpegData as CFData, nil),
           let result = Self.createThumbnailInfo(from: source, maxPixelSize: maxPixelSize) {
            let jpegOwnOrientation = MetadataExtractor.extractOrientation(fromSource: source) ?? 1
            if jpegOwnOrientation == 1 && orientation != .up {
                return CGImageOrientationHelper.oriented(result.image, orientation: orientation)
            }
            return result.image
        }

        return nil
    }

    public func prewarmLibRaw(halfSize: Bool) throws {
        guard backend == .libRaw else { return }
        _ = try cachedOrDecodeLibRaw(halfSize: halfSize)
    }

    public var hasCachedFullLibRaw: Bool {
        libRawCacheLock.lock()
        defer { libRawCacheLock.unlock() }
        return cachedFullLibRawImage != nil
    }

    public var hasCachedHalfLibRaw: Bool {
        libRawCacheLock.lock()
        defer { libRawCacheLock.unlock() }
        return cachedHalfLibRawImage != nil
    }

    public func evictFullResolutionCache() {
        libRawCacheLock.lock()
        defer { libRawCacheLock.unlock() }
        cachedFullLibRawImage = nil
        if cachedLibRawScaledPreview?.halfSize == false {
            cachedLibRawScaledPreview = nil
        }
    }

    public func evictAllDecodedCaches() {
        libRawCacheLock.lock()
        defer { libRawCacheLock.unlock() }
        cachedFullLibRawImage = nil
        cachedHalfLibRawImage = nil
        cachedLibRawScaledPreview = nil
    }

    // MARK: - Helpers

    private func cachedOrDecodeLibRawScaled(scaleFactor: Double) throws -> CIImage {
        let useHalfSize = scaleFactor <= 0.5
        let targetWidthFloat = max(1.0, nativeSize.width * scaleFactor)
        let targetWidthKey = Int(targetWidthFloat.rounded())

        libRawCacheLock.lock()
        if let cached = cachedLibRawScaledPreview,
           cached.halfSize == useHalfSize,
           cached.targetWidth == targetWidthKey {
            libRawCacheLock.unlock()
            return cached.image
        }
        libRawCacheLock.unlock()

        let baseImage = try cachedOrDecodeLibRaw(halfSize: useHalfSize)
        let currentWidth = max(1.0, baseImage.extent.width)
        let relativeScale = targetWidthFloat / currentWidth
        let scaledImage = abs(relativeScale - 1.0) > 0.002
            ? Self.scaled(baseImage, by: relativeScale)
            : baseImage
        let intermediate = scaledImage.insertingIntermediate(cache: true)

        libRawCacheLock.lock()
        defer { libRawCacheLock.unlock() }
        if let existing = cachedLibRawScaledPreview,
           existing.halfSize == useHalfSize,
           existing.targetWidth == targetWidthKey {
            return existing.image
        }
        cachedLibRawScaledPreview = (useHalfSize, targetWidthKey, intermediate)
        return intermediate
    }

    private func cachedOrDecodeLibRaw(halfSize: Bool) throws -> CIImage {
        libRawCacheLock.lock()
        if let cached = halfSize ? cachedHalfLibRawImage : cachedFullLibRawImage {
            libRawCacheLock.unlock()
            return cached
        }
        libRawCacheLock.unlock()

        let decoded = try LibRawDecoder.decodeLinear16Bit(url: url, halfSize: halfSize)

        libRawCacheLock.lock()
        defer { libRawCacheLock.unlock() }
        if halfSize {
            if let existing = cachedHalfLibRawImage {
                return existing
            }
            cachedHalfLibRawImage = decoded
        } else {
            if let existing = cachedFullLibRawImage {
                return existing
            }
            cachedFullLibRawImage = decoded
        }
        return decoded
    }

    private static func createThumbnail(from source: CGImageSource, maxPixelSize: Int?) -> CGImage? {
        createThumbnailInfo(from: source, maxPixelSize: maxPixelSize)?.image
    }

    private static func createThumbnailInfo(
        from source: CGImageSource,
        maxPixelSize: Int?
    ) -> (image: CGImage, transformApplied: Bool)? {
        if let maxPx = maxPixelSize, maxPx > 0 {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPx,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true
            ]
            if let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return (thumb, true)
            }
            let fallbackOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPx,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true
            ]
            if let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, fallbackOptions as CFDictionary) {
                return (thumb, true)
            }
            return nil
        }

        // Full-size upright preview
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (props?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (props?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let maxDim = max(width, height)
        if maxDim > 0 {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
                kCGImageSourceThumbnailMaxPixelSize: maxDim,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true
            ]
            if let upright = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return (upright, true)
            }
        }
        if let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            return (image, false)
        }
        return nil
    }

    private static func normalizedOrigin(_ image: CIImage) -> CIImage {
        let origin = image.extent.origin
        if origin.x == 0 && origin.y == 0 {
            return image
        }
        return image.transformed(by: CGAffineTransform(translationX: -origin.x, y: -origin.y))
    }

    private static func scaled(_ image: CIImage, by factor: Double) -> CIImage {
        guard let filter = CIFilter(name: "CILanczosScaleTransform") else {
            return normalizedOrigin(image.transformed(by: CGAffineTransform(scaleX: factor, y: factor)))
        }
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(factor, forKey: kCIInputScaleKey)
        filter.setValue(1.0, forKey: kCIInputAspectRatioKey)
        guard let output = filter.outputImage else {
            return normalizedOrigin(image.transformed(by: CGAffineTransform(scaleX: factor, y: factor)))
        }
        return normalizedOrigin(output)
    }

    private static func exposureAdjusted(_ image: CIImage, ev: Double) -> CIImage {
        guard let filter = CIFilter(name: "CIExposureAdjust") else {
            return image
        }
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(ev, forKey: kCIInputEVKey)
        return filter.outputImage ?? image
    }

    public static func applyCanonStandardFilmicCurve(_ image: CIImage) -> CIImage {
        // Apply Canon Standard S-curve in perceptual sRGB space, then return to linear working space.
        guard let toSRGB = CIFilter(name: "CILinearToSRGBToneCurve") else { return image }
        toSRGB.setValue(image, forKey: kCIInputImageKey)
        guard let srgbImage = toSRGB.outputImage else { return image }

        guard let curve = CIFilter(name: "CIToneCurve") else { return image }
        curve.setValue(srgbImage, forKey: kCIInputImageKey)
        curve.setValue(CIVector(x: 0.00, y: 0.00), forKey: "inputPoint0")
        curve.setValue(CIVector(x: 0.22, y: 0.14), forKey: "inputPoint1")
        curve.setValue(CIVector(x: 0.50, y: 0.50), forKey: "inputPoint2")
        curve.setValue(CIVector(x: 0.78, y: 0.82), forKey: "inputPoint3")
        curve.setValue(CIVector(x: 1.00, y: 1.00), forKey: "inputPoint4")
        guard let curvedSRGB = curve.outputImage else { return image }

        guard let toLinear = CIFilter(name: "CISRGBToneCurveToLinear") else { return image }
        toLinear.setValue(curvedSRGB, forKey: kCIInputImageKey)
        return toLinear.outputImage ?? image
    }
}

// MARK: - CGImage Orientation Helper

enum CGImageOrientationHelper {
    static func oriented(_ cgImage: CGImage, orientation: CGImagePropertyOrientation) -> CGImage {
        guard orientation != .up else { return cgImage }

        let w = cgImage.width
        let h = cgImage.height
        let swapsAxes = (5...8).contains(Int(orientation.rawValue))
        let outW = swapsAxes ? h : w
        let outH = swapsAxes ? w : h
        guard outW > 0, outH > 0 else { return cgImage }

        let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let preferredSpace: CGColorSpace = {
            if let cs = cgImage.colorSpace, cs.model == .rgb {
                return cs
            }
            return sRGB
        }()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: preferredSpace,
            bitmapInfo: bitmapInfo
        ) ?? CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: sRGB,
            bitmapInfo: bitmapInfo
        ) else {
            return cgImage
        }

        switch orientation {
        case .up:
            break
        case .upMirrored:
            ctx.translateBy(x: CGFloat(w), y: 0)
            ctx.scaleBy(x: -1, y: 1)
        case .down:
            ctx.translateBy(x: CGFloat(w), y: CGFloat(h))
            ctx.rotate(by: .pi)
        case .downMirrored:
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: 1, y: -1)
        case .leftMirrored:
            ctx.translateBy(x: CGFloat(h), y: CGFloat(w))
            ctx.rotate(by: -.pi / 2)
            ctx.scaleBy(x: 1, y: -1)
        case .right:
            ctx.translateBy(x: 0, y: CGFloat(w))
            ctx.rotate(by: -.pi / 2)
        case .rightMirrored:
            ctx.rotate(by: .pi / 2)
            ctx.scaleBy(x: 1, y: -1)
        case .left:
            ctx.translateBy(x: CGFloat(h), y: 0)
            ctx.rotate(by: .pi / 2)
        }

        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? cgImage
    }
}

// MARK: - Metadata Extraction

enum MetadataExtractor {
    private static let dateLock = NSLock()
    private static let exifDateFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return fmt
    }()

    static func extractOrientation(fromURL url: URL) -> Int? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        return extractOrientation(fromSource: source)
    }

    static func extractOrientation(fromData data: Data) -> Int? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        return extractOrientation(fromSource: source)
    }

    static func extractOrientation(fromSource source: CGImageSource) -> Int? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return nil
        }
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let value = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue
            ?? (tiff?[kCGImagePropertyTIFFOrientation] as? NSNumber)?.intValue
        if let value, (1...8).contains(value) {
            return value
        }
        return nil
    }

    static func extract(fromURL url: URL) -> PhotoMetadata? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        return extract(fromSource: source)
    }

    static func extract(fromSource source: CGImageSource) -> PhotoMetadata? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return nil
        }

        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let exifAux = props[kCGImagePropertyExifAuxDictionary] as? [CFString: Any]

        var width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        var height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0

        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue
            ?? (tiff?[kCGImagePropertyTIFFOrientation] as? NSNumber)?.intValue
            ?? 1

        if (5...8).contains(orientation) {
            swap(&width, &height)
        }

        let make = (tiff?[kCGImagePropertyTIFFMake] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = (tiff?[kCGImagePropertyTIFFModel] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let lens = ((exif?[kCGImagePropertyExifLensModel] as? String)
            ?? (exifAux?[kCGImagePropertyExifAuxLensModel] as? String))?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let iso = (exif?[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first?.intValue
        let exposureTime = (exif?[kCGImagePropertyExifExposureTime] as? NSNumber)?.doubleValue
        let fNumber = (exif?[kCGImagePropertyExifFNumber] as? NSNumber)?.doubleValue
        let focalLength = (exif?[kCGImagePropertyExifFocalLength] as? NSNumber)?.doubleValue

        let dateString = (exif?[kCGImagePropertyExifDateTimeOriginal] as? String)
            ?? (exif?[kCGImagePropertyExifDateTimeDigitized] as? String)
            ?? (tiff?[kCGImagePropertyTIFFDateTime] as? String)
        let captureDate = dateString.flatMap(parseEXIFDate)

        return PhotoMetadata(
            cameraMake: make?.isEmpty == true ? nil : make,
            cameraModel: model?.isEmpty == true ? nil : model,
            lensModel: lens?.isEmpty == true ? nil : lens,
            iso: iso,
            exposureTime: exposureTime,
            fNumber: fNumber,
            focalLength: focalLength,
            captureDate: captureDate,
            pixelWidth: width,
            pixelHeight: height
        )
    }

    private static func parseEXIFDate(_ string: String) -> Date? {
        dateLock.lock()
        defer { dateLock.unlock() }
        return exifDateFormatter.date(from: string.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

private extension PhotoMetadata {
    func mergingMissing(from other: PhotoMetadata) -> PhotoMetadata {
        PhotoMetadata(
            cameraMake: cameraMake ?? other.cameraMake,
            cameraModel: cameraModel ?? other.cameraModel,
            lensModel: lensModel ?? other.lensModel,
            iso: iso ?? other.iso,
            exposureTime: exposureTime ?? other.exposureTime,
            fNumber: fNumber ?? other.fNumber,
            focalLength: focalLength ?? other.focalLength,
            captureDate: captureDate ?? other.captureDate,
            pixelWidth: pixelWidth > 0 ? pixelWidth : other.pixelWidth,
            pixelHeight: pixelHeight > 0 ? pixelHeight : other.pixelHeight
        )
    }
}
