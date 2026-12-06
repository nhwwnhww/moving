import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import RawCore
import UniformTypeIdentifiers

public enum ExportError: Error, LocalizedError, Sendable {
    case renderFailed
    case destinationCreationFailed(URL)
    case finalizeFailed(URL)

    public var errorDescription: String? {
        switch self {
        case .renderFailed:
            return "Failed to render image for export."
        case .destinationCreationFailed(let url):
            return "Failed to create export destination at \(url.path)."
        case .finalizeFailed(let url):
            return "Failed to write exported image to \(url.path)."
        }
    }
}

public enum Exporter {
    public static func export(
        source: RawImageSource,
        settings: EditSettings,
        options: ExportOptions,
        toFolder folder: URL
    ) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

            let pipeline = EditPipeline(source: source)
            var image = try pipeline.render(settings, quality: .full)

            if let targetLongEdge = options.longEdge, targetLongEdge > 0 {
                image = resize(image, longEdge: targetLongEdge)
            }

            // Ensure opaque alpha = 1 for clean output across JPEG/HEIC/TIFF/PNG
            image = image.settingAlphaOne(in: image.extent)

            let cgColorSpace = makeCGColorSpace(options.colorSpace)
            let format: CIFormat = (options.format == .tiff16) ? .RGBA16 : .RGBA8
            let extent = image.extent
            guard !extent.isEmpty,
                  !extent.isInfinite,
                  let cgImage = RenderContext.shared.ciContext.createCGImage(
                    image,
                    from: extent,
                    format: format,
                    colorSpace: cgColorSpace
                  ) else {
                throw ExportError.renderFailed
            }

            let destinationURL = uniqueDestinationURL(
                sourceURL: source.url,
                options: options,
                folder: folder
            )

            let utType = utTypeIdentifier(for: options.format)
            guard let destination = CGImageDestinationCreateWithURL(
                destinationURL as CFURL,
                utType as CFString,
                1,
                nil
            ) else {
                throw ExportError.destinationCreationFailed(destinationURL)
            }

            var properties: [CFString: Any] = [:]
            if options.includeMetadata {
                properties.merge(readMetadata(from: source.url, width: cgImage.width, height: cgImage.height)) { _, new in new }
            }

            switch options.format {
            case .jpeg, .heic:
                properties[kCGImageDestinationLossyCompressionQuality] = min(1.0, max(0.0, options.quality))
            case .tiff16:
                properties[kCGImagePropertyTIFFDictionary] = {
                    var tiff = (properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]) ?? [:]
                    tiff[kCGImagePropertyTIFFOrientation] = 1
                    tiff[kCGImagePropertyTIFFCompression] = 5 // LZW lossless
                    return tiff
                }()
            case .png:
                break
            }

            CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
            guard CGImageDestinationFinalize(destination) else {
                throw ExportError.finalizeFailed(destinationURL)
            }

            return destinationURL
        }.value
    }

    private static func resize(_ image: CIImage, longEdge: Int) -> CIImage {
        let extent = image.extent
        let currentLong = max(extent.width, extent.height)
        guard currentLong > 0 else { return image }

        let targetLong = CGFloat(longEdge)
        let scale = targetLong / currentLong
        guard abs(scale - 1.0) > 1e-4 else { return image }

        let targetW = extent.width >= extent.height ? targetLong : max(1.0, (extent.width * scale).rounded())
        let targetH = extent.height > extent.width ? targetLong : max(1.0, (extent.height * scale).rounded())
        let sx = targetW / extent.width
        let sy = targetH / extent.height

        let normalized = extent.origin == .zero
            ? image
            : image.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))

        let scaled: CIImage
        if scale < 1.0, abs(sx - sy) < 1e-3, let lanczos = CIFilter(name: "CILanczosScaleTransform") {
            lanczos.setValue(normalized, forKey: kCIInputImageKey)
            lanczos.setValue(sx, forKey: kCIInputScaleKey)
            lanczos.setValue(1.0, forKey: kCIInputAspectRatioKey)
            scaled = lanczos.outputImage ?? normalized.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        } else {
            scaled = normalized.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        }

        return scaled.cropped(to: CGRect(x: 0, y: 0, width: targetW, height: targetH))
    }

    private static func makeCGColorSpace(_ cs: ExportColorSpace) -> CGColorSpace {
        switch cs {
        case .sRGB:
            return CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        case .displayP3:
            return CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        case .adobeRGB:
            return CGColorSpace(name: CGColorSpace.adobeRGB1998) ?? CGColorSpaceCreateDeviceRGB()
        }
    }

    private static func utTypeIdentifier(for format: ExportFormat) -> String {
        switch format {
        case .jpeg: return UTType.jpeg.identifier
        case .heic: return UTType.heic.identifier
        case .tiff16: return UTType.tiff.identifier
        case .png: return UTType.png.identifier
        }
    }

    private static func fileExtension(for format: ExportFormat) -> String {
        switch format {
        case .jpeg: return "jpg"
        case .heic: return "heic"
        case .tiff16: return "tiff"
        case .png: return "png"
        }
    }

    private static func uniqueDestinationURL(sourceURL: URL, options: ExportOptions, folder: URL) -> URL {
        let stem = sourceURL.deletingPathExtension().lastPathComponent + options.filenameSuffix
        let ext = fileExtension(for: options.format)
        let candidate = folder.appendingPathComponent(stem).appendingPathExtension(ext)
        if !FileManager.default.fileExists(atPath: candidate.path) {
            return candidate
        }
        var index = 1
        while true {
            let numbered = folder.appendingPathComponent("\(stem)-\(index)").appendingPathExtension(ext)
            if !FileManager.default.fileExists(atPath: numbered.path) {
                return numbered
            }
            index += 1
        }
    }

    private static func readMetadata(from url: URL, width: Int, height: Int) -> [CFString: Any] {
        guard let imgSource = CGImageSourceCreateWithURL(url as CFURL, nil),
              let rawProps = CGImageSourceCopyPropertiesAtIndex(imgSource, 0, nil) as? [CFString: Any] else {
            return [:]
        }

        var result: [CFString: Any] = [:]
        for key in [kCGImagePropertyExifDictionary, kCGImagePropertyExifAuxDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary] {
            if let dict = rawProps[key] {
                result[key] = dict
            }
        }
        if var tiff = rawProps[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            result[kCGImagePropertyTIFFDictionary] = tiff
        }
        result[kCGImagePropertyOrientation] = 1
        result[kCGImagePropertyPixelWidth] = width
        result[kCGImagePropertyPixelHeight] = height
        return result
    }
}
