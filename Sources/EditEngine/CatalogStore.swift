import CoreGraphics
import Foundation
import ImageIO
import RawCore
import UniformTypeIdentifiers

public struct CatalogMetadata: Codable, Equatable, Sendable {
    public var cameraMake: String?
    public var cameraModel: String?
    public var lensModel: String?
    public var iso: Int?
    public var exposureTime: Double?
    public var fNumber: Double?
    public var focalLength: Double?
    public var captureDate: Date?
    public var pixelWidth: Int
    public var pixelHeight: Int

    public init(
        cameraMake: String? = nil,
        cameraModel: String? = nil,
        lensModel: String? = nil,
        iso: Int? = nil,
        exposureTime: Double? = nil,
        fNumber: Double? = nil,
        focalLength: Double? = nil,
        captureDate: Date? = nil,
        pixelWidth: Int = 0,
        pixelHeight: Int = 0
    ) {
        self.cameraMake = cameraMake
        self.cameraModel = cameraModel
        self.lensModel = lensModel
        self.iso = iso
        self.exposureTime = exposureTime
        self.fNumber = fNumber
        self.focalLength = focalLength
        self.captureDate = captureDate
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }

    public init(from meta: PhotoMetadata) {
        self.cameraMake = meta.cameraMake
        self.cameraModel = meta.cameraModel
        self.lensModel = meta.lensModel
        self.iso = meta.iso
        self.exposureTime = meta.exposureTime
        self.fNumber = meta.fNumber
        self.focalLength = meta.focalLength
        self.captureDate = meta.captureDate
        self.pixelWidth = meta.pixelWidth
        self.pixelHeight = meta.pixelHeight
    }

    public func toPhotoMetadata() -> PhotoMetadata {
        PhotoMetadata(
            cameraMake: cameraMake,
            cameraModel: cameraModel,
            lensModel: lensModel,
            iso: iso,
            exposureTime: exposureTime,
            fNumber: fNumber,
            focalLength: focalLength,
            captureDate: captureDate,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight
        )
    }
}

public struct CatalogFilterState: Codable, Equatable, Sendable {
    public var flagFilter: String
    public var minimumRating: Int
    public var thumbnailSize: Double

    public init(
        flagFilter: String = "All",
        minimumRating: Int = 0,
        thumbnailSize: Double = 180
    ) {
        self.flagFilter = flagFilter
        self.minimumRating = minimumRating
        self.thumbnailSize = thumbnailSize
    }
}

public struct CatalogPhotoRecord: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var originalPath: String
    public var bookmarkData: Data?
    public var filename: String
    public var importedAt: Date
    public var metadata: CatalogMetadata?
    public var rating: Int
    public var flag: PickFlag
    public var settings: EditSettings

    public init(
        id: UUID = UUID(),
        originalPath: String,
        bookmarkData: Data? = nil,
        filename: String,
        importedAt: Date = Date(),
        metadata: CatalogMetadata? = nil,
        rating: Int = 0,
        flag: PickFlag = .none,
        settings: EditSettings = .default
    ) {
        self.id = id
        self.originalPath = originalPath
        self.bookmarkData = bookmarkData
        self.filename = filename
        self.importedAt = importedAt
        self.metadata = metadata
        self.rating = rating
        self.flag = flag
        self.settings = settings
    }
}

/// Global workspace mode (Plan A isolation): Photo and Video share one catalog but never mix in the UI.
public enum MediaMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case photo
    case video

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .photo: "Photo"
        case .video: "Video"
        }
    }
}

public struct CatalogDocument: Codable, Equatable, Sendable {
    public var version: Int
    public var updatedAt: Date
    public var filterState: CatalogFilterState
    public var activePhotoID: UUID?
    public var photos: [CatalogPhotoRecord]
    /// Added for Video Mode. Absent in legacy (RawLab) catalogs; decodes as empty.
    public var videos: [CatalogVideoRecord]
    public var activeVideoID: UUID?
    public var mediaMode: MediaMode
    public var timeline: VideoTimelineSequence

    public init(
        version: Int = 1,
        updatedAt: Date = Date(),
        filterState: CatalogFilterState = CatalogFilterState(),
        activePhotoID: UUID? = nil,
        photos: [CatalogPhotoRecord] = [],
        videos: [CatalogVideoRecord] = [],
        activeVideoID: UUID? = nil,
        mediaMode: MediaMode = .photo,
        timeline: VideoTimelineSequence = VideoTimelineSequence()
    ) {
        self.version = version
        self.updatedAt = updatedAt
        self.filterState = filterState
        self.activePhotoID = activePhotoID
        self.photos = photos
        self.videos = videos
        self.activeVideoID = activeVideoID
        self.mediaMode = mediaMode
        self.timeline = timeline
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.version = try container.decode(Int.self, forKey: .version)
        self.updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        self.filterState = try container.decode(CatalogFilterState.self, forKey: .filterState)
        self.activePhotoID = try container.decodeIfPresent(UUID.self, forKey: .activePhotoID)
        self.photos = try container.decode([CatalogPhotoRecord].self, forKey: .photos)
        self.videos = try container.decodeIfPresent([CatalogVideoRecord].self, forKey: .videos) ?? []
        self.activeVideoID = try container.decodeIfPresent(UUID.self, forKey: .activeVideoID)
        self.mediaMode = try container.decodeIfPresent(MediaMode.self, forKey: .mediaMode) ?? .photo
        self.timeline = try container.decodeIfPresent(VideoTimelineSequence.self, forKey: .timeline) ?? VideoTimelineSequence()
    }
}

public enum CatalogStore {
    public static func catalogURL(in baseDirectory: URL) -> URL {
        baseDirectory.appendingPathComponent("catalog.json", isDirectory: false)
    }

    public static func thumbnailsDirectory(in baseDirectory: URL) -> URL {
        SidecarStore.cacheDirectory(in: baseDirectory)
            .appendingPathComponent("thumbnails", isDirectory: true)
    }

    public static func thumbnailURL(for photoID: UUID, in baseDirectory: URL) -> URL {
        thumbnailsDirectory(in: baseDirectory)
            .appendingPathComponent("\(photoID.uuidString).jpg", isDirectory: false)
    }

    public static func prepareCatalogDirectory(_ baseDirectory: URL) throws {
        try SidecarStore.prepareStorageDirectory(baseDirectory)
        try FileManager.default.createDirectory(
            at: thumbnailsDirectory(in: baseDirectory),
            withIntermediateDirectories: true
        )
    }

    public static func catalogExists(in baseDirectory: URL) -> Bool {
        FileManager.default.fileExists(atPath: catalogURL(in: baseDirectory).path)
    }

    public static func load(from baseDirectory: URL) throws -> CatalogDocument? {
        let url = catalogURL(in: baseDirectory)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(CatalogDocument.self, from: data)
    }

    public static func save(_ document: CatalogDocument, to baseDirectory: URL) throws {
        try prepareCatalogDirectory(baseDirectory)
        var doc = document
        doc.updatedAt = Date()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(doc)
        try data.write(to: catalogURL(in: baseDirectory), options: .atomic)
    }

    public static func saveThumbnail(_ image: CGImage, for photoID: UUID, in baseDirectory: URL) throws {
        let dir = thumbnailsDirectory(in: baseDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = thumbnailURL(for: photoID, in: baseDirectory)
        let jpegType = UTType.jpeg.identifier as CFString
        guard let dest = CGImageDestinationCreateWithURL(target as CFURL, jpegType, 1, nil) else {
            return
        }
        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.85
        ]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        CGImageDestinationFinalize(dest)
    }

    public static func loadThumbnail(for photoID: UUID, in baseDirectory: URL) -> CGImage? {
        let url = thumbnailURL(for: photoID, in: baseDirectory)
        guard FileManager.default.fileExists(atPath: url.path),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) > 0 else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    public static func deleteThumbnail(for photoID: UUID, in baseDirectory: URL) {
        let url = thumbnailURL(for: photoID, in: baseDirectory)
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    public static func createBookmark(for url: URL) -> Data? {
        if let data = try? url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) {
            return data
        }
        return try? url.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }

    public static func resolveBookmark(_ data: Data) -> (url: URL, isStale: Bool, isSecurityScoped: Bool)? {
        var stale = false
        if let url = try? URL(
            resolvingBookmarkData: data,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        ) {
            return (url, stale, true)
        }
        var plainStale = false
        if let url = try? URL(
            resolvingBookmarkData: data,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &plainStale
        ) {
            return (url, plainStale, false)
        }
        return nil
    }
}
