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
        let isCR3 = url.pathExtension.lowercased() == "cr3"

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]

        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            if isCR3 {
                let sourceOrientation = MetadataExtractor.extractOrientation(fromSource: source) ?? 1
                if sourceOrientation == 1,
                   let cr3Orient = CR3Container.orientation(from: url),
                   cr3Orient != 1,
                   let cgOrient = CGImagePropertyOrientation(rawValue: UInt32(cr3Orient)) {
                    let needsAxisSwap = (5...8).contains(cr3Orient)
                    if !needsAxisSwap || thumb.width >= thumb.height {
                        return CGImageOrientationHelper.oriented(thumb, orientation: cgOrient)
                    }
                }
            }
            return thumb
        }

        if isCR3,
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
               cr3Orient != 1,
               let cgOrient = CGImagePropertyOrientation(rawValue: UInt32(cr3Orient)) {
                return CGImageOrientationHelper.oriented(thumb, orientation: cgOrient)
            }
            return thumb
        }

        return nil
    }
}
