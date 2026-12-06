import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum PreviewLevel: String, Sendable, CaseIterable {
    case standard
    case full

    var jpegQuality: CGFloat {
        switch self {
        case .standard: return 0.88
        case .full: return 0.92
        }
    }

    var maxLongEdge: Int? {
        switch self {
        case .standard: return 2048
        case .full: return nil
        }
    }
}

/// Manages the 3-level disk preview pyramid under `<RawLab Data>/Cache/previews/{standard,full}/`.
/// Level 0 lives in `Cache/thumbnails/` (managed by `CatalogStore`) and embedded JPEGs.
/// Level 1 (`standard`) stores ~2048px screen-sized previews keyed by settings fingerprint.
/// Level 2 (`full`) stores 1:1 full-resolution previews keyed by settings fingerprint.
public enum PreviewPyramidStore {
    public static func previewsRootDirectory(in baseDirectory: URL) -> URL {
        SidecarStore.cacheDirectory(in: baseDirectory)
            .appendingPathComponent("previews", isDirectory: true)
    }

    public static func previewsDirectory(level: PreviewLevel, in baseDirectory: URL) -> URL {
        previewsRootDirectory(in: baseDirectory)
            .appendingPathComponent(level.rawValue, isDirectory: true)
    }

    public static func previewURL(
        for photoID: UUID,
        level: PreviewLevel,
        fingerprint: String,
        in baseDirectory: URL
    ) -> URL {
        previewsDirectory(level: level, in: baseDirectory)
            .appendingPathComponent("\(photoID.uuidString)_\(fingerprint).jpg", isDirectory: false)
    }

    /// Deterministic 64-bit FNV-1a hex digest of `EditSettings` + `showBeforeAfter`.
    public static func settingsFingerprint(_ settings: EditSettings, showBeforeAfter: Bool) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var bytes: [UInt8] = (try? encoder.encode(settings)).map { Array($0) } ?? []
        bytes.append(showBeforeAfter ? 1 : 0)

        var hash: UInt64 = 0xcbf29ce484222325
        let prime: UInt64 = 0x100000001b3
        for b in bytes {
            hash ^= UInt64(b)
            hash &*= prime
        }
        return String(format: "%016llx", hash)
    }

    public static func loadPreview(
        for photoID: UUID,
        level: PreviewLevel,
        fingerprint: String,
        in baseDirectory: URL
    ) -> CGImage? {
        let url = previewURL(for: photoID, level: level, fingerprint: fingerprint, in: baseDirectory)
        guard FileManager.default.fileExists(atPath: url.path),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) > 0 else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceShouldCache: true
        ]
        return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
    }

    public static func savePreview(
        _ image: CGImage,
        for photoID: UUID,
        level: PreviewLevel,
        fingerprint: String,
        in baseDirectory: URL
    ) throws {
        let dir = previewsDirectory(level: level, in: baseDirectory)
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let imageToWrite: CGImage
        if let maxEdge = level.maxLongEdge {
            imageToWrite = downscaledIfNeeded(image, maxLongEdge: maxEdge) ?? image
        } else {
            imageToWrite = image
        }

        let target = previewURL(for: photoID, level: level, fingerprint: fingerprint, in: baseDirectory)
        let tempURL = dir.appendingPathComponent(".\(photoID.uuidString)_\(UUID().uuidString).tmp.jpg")

        let jpegType = UTType.jpeg.identifier as CFString
        guard let dest = CGImageDestinationCreateWithURL(tempURL as CFURL, jpegType, 1, nil) else {
            return
        }
        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: level.jpegQuality
        ]
        CGImageDestinationAddImage(dest, imageToWrite, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            try? fm.removeItem(at: tempURL)
            return
        }

        if fm.fileExists(atPath: target.path) {
            _ = try? fm.replaceItemAt(target, withItemAt: tempURL)
        } else {
            try fm.moveItem(at: tempURL, to: target)
        }

        // Prune older fingerprint files for the same photo and level to keep cache bounded
        let prefix = "\(photoID.uuidString)_"
        let keepName = target.lastPathComponent
        if let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for entry in entries where entry.lastPathComponent.hasPrefix(prefix) && entry.lastPathComponent != keepName {
                try? fm.removeItem(at: entry)
            }
        }
    }

    public static func deletePreviews(for photoID: UUID, in baseDirectory: URL) {
        let fm = FileManager.default
        let prefix = "\(photoID.uuidString)_"
        for level in PreviewLevel.allCases {
            let dir = previewsDirectory(level: level, in: baseDirectory)
            guard let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
                continue
            }
            for entry in entries where entry.lastPathComponent.hasPrefix(prefix) {
                try? fm.removeItem(at: entry)
            }
        }
    }

    private static func downscaledIfNeeded(_ image: CGImage, maxLongEdge: Int) -> CGImage? {
        let w = image.width
        let h = image.height
        let longEdge = max(w, h)
        guard longEdge > maxLongEdge, maxLongEdge > 0 else { return image }

        let scale = Double(maxLongEdge) / Double(longEdge)
        let targetW = max(1, Int((Double(w) * scale).rounded()))
        let targetH = max(1, Int((Double(h) * scale).rounded()))
        let colorSpace = image.colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

        guard let ctx = CGContext(
            data: nil,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        return ctx.makeImage()
    }
}
