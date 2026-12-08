import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// Centralized video container extension and UTType matching for Moving's Video Mode.
public enum VideoSupportedFormats {
    /// Core QuickTime / ISO Base Media extensions natively supported by AVFoundation.
    public static let coreVideoExtensions: Set<String> = [
        "mp4", "mov", "m4v"
    ]

    /// Broadcast / transport-stream extensions supported where AVFoundation decoders are available.
    public static let broadcastVideoExtensions: Set<String> = [
        "mts", "m2ts", "mxf"
    ]

    /// All recognized video container extensions (lowercase, without leading dot).
    public static let videoExtensions: Set<String> = coreVideoExtensions.union(broadcastVideoExtensions)

    /// Ordered `UTType` list for open panels, drag-and-drop, and type conformance checks.
    public static let allowedContentTypes: [UTType] = {
        var types: [UTType] = [.mpeg4Movie, .quickTimeMovie, .appleProtectedMPEG4Video]
        for ext in ["m4v", "mts", "m2ts", "mxf"] {
            if let utType = UTType(filenameExtension: ext), !types.contains(utType) {
                types.append(utType)
            }
        }
        return types
    }()

    /// Case-insensitive extension check supporting optional leading `.`.
    public static func isSupportedExtension(_ pathExtension: String) -> Bool {
        var normalized = pathExtension
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if normalized.hasPrefix(".") {
            normalized.removeFirst()
        }
        return videoExtensions.contains(normalized)
    }

    /// Checks whether a `UTType` matches one of the supported video container types.
    public static func isSupportedContentType(_ contentType: UTType) -> Bool {
        if allowedContentTypes.contains(where: { contentType.conforms(to: $0) }) {
            return true
        }
        if let preferredExt = contentType.preferredFilenameExtension {
            return isSupportedExtension(preferredExt)
        }
        return false
    }

    /// Synchronous extension / UTType check for file discovery, open panels, and drag-and-drop.
    public static func isSupportedVideo(_ url: URL) -> Bool {
        if isSupportedExtension(url.pathExtension) {
            return true
        }
        if let contentType = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType {
            return isSupportedContentType(contentType)
        }
        return false
    }

    /// Verifies that a supported URL is actually readable with at least one video track via AVFoundation
    /// (particularly useful for `.mts`, `.m2ts`, and `.mxf` containers that depend on system codec availability).
    public static func isAVFoundationReadable(_ url: URL) async -> Bool {
        guard isSupportedVideo(url),
              FileManager.default.fileExists(atPath: url.path) else {
            return false
        }
        let asset = AVURLAsset(url: url)
        guard (try? await asset.load(.isReadable)) == true else {
            return false
        }
        let tracks = try? await asset.loadTracks(withMediaType: .video)
        return !(tracks?.isEmpty ?? true)
    }
}
