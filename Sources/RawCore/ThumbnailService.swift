import Foundation
import CoreGraphics
import ImageIO

public enum ThumbnailService {
    public static func thumbnail(for url: URL, maxPixelSize: Int) async -> CGImage? {
        guard maxPixelSize > 0 else { return nil }
        return await Task.detached(priority: .userInitiated) {
            generateThumbnail(for: url, maxPixelSize: maxPixelSize)
        }.value
    }

    private static func generateThumbnail(for url: URL, maxPixelSize: Int) -> CGImage? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]

        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return thumb
        }

        if url.pathExtension.lowercased() == "cr3",
           let jpegData = try? CR3Container.extractLargestJPEG(from: url),
           let source = CGImageSourceCreateWithData(jpegData as CFData, nil) {
            let fallbackOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, fallbackOptions as CFDictionary) else {
                return nil
            }
            let jpegOwnOrientation = MetadataExtractor.extractOrientation(fromSource: source) ?? 1
            if jpegOwnOrientation == 1,
               let cr3Orient = CR3Container.orientation(from: url),
               let cgOrient = CGImagePropertyOrientation(rawValue: UInt32(cr3Orient)),
               cgOrient != .up {
                return CGImageOrientationHelper.oriented(thumb, orientation: cgOrient)
            }
            return thumb
        }

        return nil
    }
}
