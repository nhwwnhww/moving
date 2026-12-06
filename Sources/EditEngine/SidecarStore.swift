import CryptoKit
import Foundation

public enum SidecarStore {
    public static func sidecarURL(for imageURL: URL) -> URL {
        let primary = primarySidecarURL(for: imageURL)
        let parentDir = imageURL.deletingLastPathComponent()
        if FileManager.default.fileExists(atPath: primary.path) ||
           FileManager.default.isWritableFile(atPath: parentDir.path) {
            return primary
        }
        return fallbackSidecarURL(for: imageURL)
    }

    public static func load(for imageURL: URL) -> SidecarDocument? {
        let decoder = JSONDecoder()
        let primary = primarySidecarURL(for: imageURL)
        if let data = try? Data(contentsOf: primary),
           let doc = try? decoder.decode(SidecarDocument.self, from: data) {
            return doc
        }
        let fallback = fallbackSidecarURL(for: imageURL)
        if let data = try? Data(contentsOf: fallback),
           let doc = try? decoder.decode(SidecarDocument.self, from: data) {
            return doc
        }
        return nil
    }

    public static func save(_ doc: SidecarDocument, for imageURL: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(doc)

        let primary = primarySidecarURL(for: imageURL)
        let parentDir = imageURL.deletingLastPathComponent()
        if FileManager.default.isWritableFile(atPath: parentDir.path) {
            do {
                try data.write(to: primary, options: .atomic)
                return
            } catch {
                // Fall through to Application Support fallback if primary write fails
            }
        }

        let fallback = fallbackSidecarURL(for: imageURL)
        try FileManager.default.createDirectory(
            at: fallback.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: fallback, options: .atomic)
    }

    private static func primarySidecarURL(for imageURL: URL) -> URL {
        let dir = imageURL.deletingLastPathComponent()
        return dir.appendingPathComponent(imageURL.lastPathComponent + ".rawlab.json")
    }

    private static func fallbackSidecarURL(for imageURL: URL) -> URL {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = appSupport
            .appendingPathComponent("RawLab", isDirectory: true)
            .appendingPathComponent("Sidecars", isDirectory: true)

        let standardizedPath = imageURL.standardizedFileURL.path
        let digest = SHA256.hash(data: Data(standardizedPath.utf8))
        let hashPrefix = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        let filename = "\(hashPrefix)_\(imageURL.lastPathComponent).rawlab.json"
        return dir.appendingPathComponent(filename)
    }
}
