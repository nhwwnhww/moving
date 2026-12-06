import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Persists single-channel grayscale AI masks under `<RawLab Data>/Cache/masks/<key>.png`
/// with a bounded in-memory LRU cache of linear alpha `CIImage` masks.
public enum MaskStore {
    private static let memoryCache = LRUCache<String, CIImage>(capacity: 24)

    public static func resolveBaseDirectory(_ explicit: URL?) -> URL {
        explicit
            ?? SidecarStore.storageDirectory
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("RawLabMasks", isDirectory: true)
    }

    public static func masksDirectory(in baseDirectory: URL) -> URL {
        SidecarStore.cacheDirectory(in: baseDirectory)
            .appendingPathComponent("masks", isDirectory: true)
    }

    public static func modelsDirectory(in baseDirectory: URL) -> URL {
        baseDirectory.appendingPathComponent("Models", isDirectory: true)
    }

    public static func cacheKey(photoID: UUID, kind: MaskKind) -> String {
        // Background reuses the Subject foreground mask with `isInverted = true`
        let canonicalKind: MaskKind = (kind == .background) ? .subject : kind
        return "\(photoID.uuidString)_\(canonicalKind.rawValue)"
    }

    public static func maskURL(forKey key: String, in baseDirectory: URL? = SidecarStore.storageDirectory) -> URL {
        let base = resolveBaseDirectory(baseDirectory)
        return masksDirectory(in: base)
            .appendingPathComponent("\(key).png", isDirectory: false)
    }

    public static func maskExists(forKey key: String, in baseDirectory: URL? = SidecarStore.storageDirectory) -> Bool {
        let url = maskURL(forKey: key, in: baseDirectory)
        return FileManager.default.fileExists(atPath: url.path)
    }

    public static func saveMask(
        _ maskCGImage: CGImage,
        forKey key: String,
        in baseDirectory: URL? = SidecarStore.storageDirectory
    ) throws {
        let base = resolveBaseDirectory(baseDirectory)
        let dir = masksDirectory(in: base)
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let grayImage = convertToSingleChannelGray(maskCGImage) ?? maskCGImage
        let target = maskURL(forKey: key, in: base)
        let tempURL = dir.appendingPathComponent(".\(key)_\(UUID().uuidString).tmp.png")

        let pngType = UTType.png.identifier as CFString
        guard let dest = CGImageDestinationCreateWithURL(tempURL as CFURL, pngType, 1, nil) else {
            return
        }
        CGImageDestinationAddImage(dest, grayImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            try? fm.removeItem(at: tempURL)
            return
        }

        if fm.fileExists(atPath: target.path) {
            _ = try? fm.replaceItemAt(target, withItemAt: tempURL)
        } else {
            try fm.moveItem(at: tempURL, to: target)
        }

        let linearCI = makeLinearMaskCIImage(from: grayImage)
        memoryCache.set(memoryKey(key, base: base), value: linearCI)
    }

    public static func loadMaskCIImage(
        forKey key: String,
        in baseDirectory: URL? = SidecarStore.storageDirectory
    ) -> CIImage? {
        guard !key.isEmpty else { return nil }
        let base = resolveBaseDirectory(baseDirectory)
        let mKey = memoryKey(key, base: base)
        if let cached = memoryCache.get(mKey) {
            return cached
        }

        let url = maskURL(forKey: key, in: base)
        guard FileManager.default.fileExists(atPath: url.path),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) > 0 else {
            return nil
        }

        let options: [CFString: Any] = [
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceShouldCache: true
        ]
        guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }

        let linearCI = makeLinearMaskCIImage(from: cgImage)
        memoryCache.set(mKey, value: linearCI)
        return linearCI
    }

    public static func deleteMasks(
        for photoID: UUID,
        in baseDirectory: URL? = SidecarStore.storageDirectory
    ) {
        let base = resolveBaseDirectory(baseDirectory)
        let dir = masksDirectory(in: base)
        let prefix = "\(photoID.uuidString)_"
        let fm = FileManager.default

        if let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for entry in entries where entry.lastPathComponent.hasPrefix(prefix) {
                try? fm.removeItem(at: entry)
            }
        }
        _ = memoryCache.removeAll { $0.contains(prefix) }
    }

    // MARK: - Helpers

    private static func memoryKey(_ key: String, base: URL) -> String {
        "\(base.standardizedFileURL.path)|\(key)"
    }

    private static func makeLinearMaskCIImage(from cgImage: CGImage) -> CIImage {
        // Disable color-management so grayscale values 0...255 map linearly to 0.0...1.0
        var ci = CIImage(cgImage: cgImage, options: [.colorSpace: NSNull()])
        if ci.extent.origin != .zero {
            ci = ci.transformed(
                by: CGAffineTransform(translationX: -ci.extent.origin.x, y: -ci.extent.origin.y)
            )
        }
        return ci
    }

    private static func convertToSingleChannelGray(_ image: CGImage) -> CGImage? {
        if image.bitsPerComponent == 8,
           image.bitsPerPixel == 8,
           image.colorSpace?.model == .monochrome {
            return image
        }
        let w = image.width
        let h = image.height
        guard w > 0, h > 0 else { return nil }
        let graySpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: graySpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }
}
