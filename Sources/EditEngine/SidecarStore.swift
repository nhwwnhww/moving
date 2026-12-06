import CryptoKit
import Foundation

public enum SidecarStore {
    private static let storageLock = NSLock()
    private static var _storageDirectory: URL?

    /// Optional dedicated workspace folder for storing sidecar JSON files (`<base>/Sidecars/`)
    /// and temporary caches (`<base>/Cache/`). When nil, falls back to beside-image sidecars.
    public static var storageDirectory: URL? {
        get {
            storageLock.lock()
            defer { storageLock.unlock() }
            return _storageDirectory
        }
        set {
            storageLock.lock()
            _storageDirectory = newValue
            storageLock.unlock()
        }
    }

    public static func sidecarsDirectory(in baseDirectory: URL) -> URL {
        baseDirectory.appendingPathComponent("Sidecars", isDirectory: true)
    }

    public static func cacheDirectory(in baseDirectory: URL) -> URL {
        baseDirectory.appendingPathComponent("Cache", isDirectory: true)
    }

    public static func prepareStorageDirectory(_ baseDirectory: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: sidecarsDirectory(in: baseDirectory), withIntermediateDirectories: true)
        try fm.createDirectory(at: cacheDirectory(in: baseDirectory), withIntermediateDirectories: true)
    }

    public static func sidecarURL(for imageURL: URL) -> URL {
        if let baseDir = storageDirectory {
            return hashedSidecarURL(for: imageURL, in: sidecarsDirectory(in: baseDir))
        }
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

        if let baseDir = storageDirectory {
            let workspaceSidecar = hashedSidecarURL(for: imageURL, in: sidecarsDirectory(in: baseDir))
            if let data = try? Data(contentsOf: workspaceSidecar),
               let doc = try? decoder.decode(SidecarDocument.self, from: data) {
                return doc
            }
            // Read-only fallback to legacy beside-image sidecar if present
            let legacy = primarySidecarURL(for: imageURL)
            if let data = try? Data(contentsOf: legacy),
               let doc = try? decoder.decode(SidecarDocument.self, from: data) {
                return doc
            }
            return nil
        }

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

        if let baseDir = storageDirectory {
            let sidecarsDir = sidecarsDirectory(in: baseDir)
            try FileManager.default.createDirectory(at: sidecarsDir, withIntermediateDirectories: true)
            let target = hashedSidecarURL(for: imageURL, in: sidecarsDir)
            try data.write(to: target, options: .atomic)
            return
        }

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

    private static func hashedSidecarURL(for imageURL: URL, in sidecarsDirectory: URL) -> URL {
        let standardizedPath = imageURL.standardizedFileURL.path
        let digest = SHA256.hash(data: Data(standardizedPath.utf8))
        let hashPrefix = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        let filename = "\(hashPrefix)_\(imageURL.lastPathComponent).rawlab.json"
        return sidecarsDirectory.appendingPathComponent(filename)
    }

    private static func fallbackSidecarURL(for imageURL: URL) -> URL {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = appSupport
            .appendingPathComponent("RawLab", isDirectory: true)
            .appendingPathComponent("Sidecars", isDirectory: true)
        return hashedSidecarURL(for: imageURL, in: dir)
    }
}
