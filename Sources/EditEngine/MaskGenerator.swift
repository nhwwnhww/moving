import CoreGraphics
import CoreImage
import CoreML
import Foundation
import Vision

public enum MaskGenerationError: Error, LocalizedError, Sendable {
    case noSubjectDetected
    case noPersonDetected
    case skyModelMissing(modelsDirectory: URL)
    case inferenceFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noSubjectDetected:
            return "No foreground subject detected in this photo."
        case .noPersonDetected:
            return "No person detected in this photo."
        case .skyModelMissing(let dir):
            return "Sky segmentation CoreML model not found. Place a SkySegmentation / DeepLabV3 `.mlpackage` or `.mlmodelc` in \(dir.path)."
        case .inferenceFailed(let reason):
            return "Mask generation failed: \(reason)"
        }
    }
}

/// Asynchronous AI mask generator powered by Apple Vision (`VNGenerateForegroundInstanceMaskRequest`,
/// `VNGeneratePersonSegmentationRequest`) + optional CoreML sky segmentation + `CIGuidedFilter` refinement.
public enum MaskGenerator {
    public static func generateMask(
        kind: MaskKind,
        photoID: UUID,
        guideImage: CGImage,
        baseDirectory: URL? = SidecarStore.storageDirectory
    ) async throws -> String {
        let resolvedBase = MaskStore.resolveBaseDirectory(baseDirectory)
        let key = MaskStore.cacheKey(photoID: photoID, kind: kind)

        if MaskStore.maskExists(forKey: key, in: resolvedBase) {
            return key
        }

        return try await Task.detached(priority: .userInitiated) {
            if Task.isCancelled { throw CancellationError() }

            let rawMaskCI: CIImage
            switch kind {
            case .subject, .background:
                rawMaskCI = try generateSubjectMaskCI(from: guideImage)
            case .people:
                rawMaskCI = try generatePeopleMaskCI(from: guideImage)
            case .sky:
                rawMaskCI = try generateSkyMaskCI(from: guideImage, baseDirectory: resolvedBase)
            }

            if Task.isCancelled { throw CancellationError() }

            let guideCI = CIImage(cgImage: guideImage)
            let refinedCI = refineMask(rawMaskCI, guideImage: guideCI)

            guard let grayCG = renderLinearGrayCGImage(refinedCI, extent: guideCI.extent) else {
                throw MaskGenerationError.inferenceFailed("Unable to rasterize refined mask buffer.")
            }

            try MaskStore.saveMask(grayCG, forKey: key, in: resolvedBase)
            return key
        }.value
    }

    // MARK: - Vision & CoreML Generators

    private static func generateSubjectMaskCI(from guideImage: CGImage) throws -> CIImage {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: guideImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            throw MaskGenerationError.inferenceFailed(error.localizedDescription)
        }

        guard let observation = request.results?.first, !observation.allInstances.isEmpty else {
            throw MaskGenerationError.noSubjectDetected
        }

        do {
            let buffer = try observation.generateScaledMaskForImage(
                forInstances: observation.allInstances,
                from: handler
            )
            return makeLinearCIImage(from: buffer)
        } catch {
            throw MaskGenerationError.inferenceFailed(error.localizedDescription)
        }
    }

    private static func generatePeopleMaskCI(from guideImage: CGImage) throws -> CIImage {
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .accurate
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8

        let handler = VNImageRequestHandler(cgImage: guideImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            throw MaskGenerationError.inferenceFailed(error.localizedDescription)
        }

        guard let observation = request.results?.first else {
            throw MaskGenerationError.noPersonDetected
        }

        let ci = makeLinearCIImage(from: observation.pixelBuffer)
        guard maxMaskIntensity(ci) > 0.05 else {
            throw MaskGenerationError.noPersonDetected
        }
        return ci
    }

    private static func generateSkyMaskCI(from guideImage: CGImage, baseDirectory: URL) throws -> CIImage {
        let modelsDir = MaskStore.modelsDirectory(in: baseDirectory)
        guard let modelURL = findSkyModelURL(in: modelsDir) else {
            throw MaskGenerationError.skyModelMissing(modelsDirectory: modelsDir)
        }

        let compiledURL: URL
        if modelURL.pathExtension.lowercased() == "mlmodelc" {
            compiledURL = modelURL
        } else {
            compiledURL = try MLModel.compileModel(at: modelURL)
        }

        let mlModel = try MLModel(contentsOf: compiledURL)
        let vnModel = try VNCoreMLModel(for: mlModel)
        let request = VNCoreMLRequest(model: vnModel)
        request.imageCropAndScaleOption = .scaleFill

        let handler = VNImageRequestHandler(cgImage: guideImage, options: [:])
        try handler.perform([request])

        if let pbObs = request.results?.first as? VNPixelBufferObservation {
            return makeLinearCIImage(from: pbObs.pixelBuffer)
        }
        if let featObs = request.results?.first as? VNCoreMLFeatureValueObservation,
           let multiArray = featObs.featureValue.multiArrayValue,
           let extracted = multiArrayToMaskCGImage(multiArray) {
            return CIImage(cgImage: extracted, options: [.colorSpace: NSNull()])
        }
        throw MaskGenerationError.inferenceFailed("Unsupported Sky CoreML model output format.")
    }

    public static func findSkyModelURL(in modelsDirectory: URL) -> URL? {
        let preferredNames = ["SkySegmentation", "DeepLabV3", "SegFormer", "sky_segmentation"]
        let extensions = ["mlmodelc", "mlpackage", "mlmodel"]
        let fm = FileManager.default

        for name in preferredNames {
            for ext in extensions {
                let candidate = modelsDirectory.appendingPathComponent("\(name).\(ext)")
                if fm.fileExists(atPath: candidate.path) {
                    return candidate
                }
            }
        }
        if let items = try? fm.contentsOfDirectory(at: modelsDirectory, includingPropertiesForKeys: nil) {
            for item in items where extensions.contains(item.pathExtension.lowercased()) {
                return item
            }
        }
        for name in preferredNames {
            for ext in extensions {
                if let url = Bundle.main.url(forResource: name, withExtension: ext) {
                    return url
                }
            }
        }
        return nil
    }

    // MARK: - Guided Filter Edge Refinement

    private static func refineMask(_ rawMask: CIImage, guideImage: CIImage) -> CIImage {
        let targetExtent = guideImage.extent
        guard !targetExtent.isEmpty,
              !rawMask.extent.isEmpty,
              rawMask.extent.width > 0,
              rawMask.extent.height > 0 else {
            return rawMask.cropped(to: targetExtent)
        }

        var normalizedMask = rawMask
        if normalizedMask.extent.origin != .zero {
            normalizedMask = normalizedMask.transformed(
                by: CGAffineTransform(
                    translationX: -normalizedMask.extent.origin.x,
                    y: -normalizedMask.extent.origin.y
                )
            )
        }

        let sx = targetExtent.width / normalizedMask.extent.width
        let sy = targetExtent.height / normalizedMask.extent.height
        var scaledMask = normalizedMask
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            .cropped(to: targetExtent)

        if targetExtent.origin != .zero {
            scaledMask = scaledMask.transformed(
                by: CGAffineTransform(translationX: targetExtent.origin.x, y: targetExtent.origin.y)
            )
        }

        let refined: CIImage
        if let guided = CIFilter(name: "CIGuidedFilter") {
            guided.setValue(scaledMask, forKey: kCIInputImageKey)
            guided.setValue(guideImage, forKey: "inputGuideImage")
            guided.setValue(4.0, forKey: "inputRadius")
            guided.setValue(1e-4, forKey: "inputEpsilon")
            refined = guided.outputImage?.cropped(to: targetExtent) ?? scaledMask
        } else {
            refined = scaledMask
        }

        let clamped = refined.applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)
        ])
        return clamped.cropped(to: targetExtent)
    }

    // MARK: - Pixel Buffer & Raster Helpers

    private static func makeLinearCIImage(from pixelBuffer: CVPixelBuffer) -> CIImage {
        var ci = CIImage(cvPixelBuffer: pixelBuffer, options: [.colorSpace: NSNull()])
        if ci.extent.origin != .zero {
            ci = ci.transformed(
                by: CGAffineTransform(translationX: -ci.extent.origin.x, y: -ci.extent.origin.y)
            )
        }
        return ci
    }

    private static func maxMaskIntensity(_ ciImage: CIImage) -> Double {
        let extent = ciImage.extent
        guard !extent.isEmpty,
              let areaMax = CIFilter(name: "CIAreaMaximum", parameters: [
                kCIInputImageKey: ciImage,
                kCIInputExtentKey: CIVector(cgRect: extent)
              ])?.outputImage else {
            return 1.0
        }
        var pixel = [UInt8](repeating: 0, count: 4)
        RenderContext.shared.ciContext.render(
            areaMax,
            toBitmap: &pixel,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: nil
        )
        return Double(pixel[0]) / 255.0
    }

    private static func renderLinearGrayCGImage(_ image: CIImage, extent: CGRect) -> CGImage? {
        let integral = extent.integral
        let width = Int(integral.width)
        let height = Int(integral.height)
        guard width > 0, height > 0 else { return nil }

        var bytes = Data(count: width * height)
        bytes.withUnsafeMutableBytes { rawPtr in
            guard let basePtr = rawPtr.baseAddress else { return }
            RenderContext.shared.ciContext.render(
                image,
                toBitmap: basePtr,
                rowBytes: width,
                bounds: integral,
                format: .R8,
                colorSpace: nil
            )
        }

        guard let provider = CGDataProvider(data: bytes as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    private static func multiArrayToMaskCGImage(_ array: MLMultiArray) -> CGImage? {
        let shape = array.shape.map(\.intValue)
        guard shape.count >= 2 else { return nil }
        let height = shape[shape.count - 2]
        let width = shape[shape.count - 1]
        guard width > 0, height > 0 else { return nil }

        let count = width * height
        var pixels = [UInt8](repeating: 0, count: count)
        let ptr = array.dataPointer

        switch array.dataType {
        case .float32:
            let floats = ptr.bindMemory(to: Float.self, capacity: array.count)
            for i in 0..<count {
                let v = min(max(floats[i], 0), 1)
                pixels[i] = UInt8((v * 255.0).rounded())
            }
        case .int32:
            let ints = ptr.bindMemory(to: Int32.self, capacity: array.count)
            // Standard sky class index heuristic for DeepLab / ADE20K or binary foreground (1 or 2)
            for i in 0..<count {
                let cls = ints[i]
                pixels[i] = (cls == 1 || cls == 2) ? 255 : 0
            }
        default:
            return nil
        }

        let data = Data(pixels)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}
