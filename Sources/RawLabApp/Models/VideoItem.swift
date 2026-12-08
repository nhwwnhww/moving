import CoreGraphics
import EditEngine
import Foundation

/// `@MainActor` observable model representing a cataloged video clip.
/// Mirrors `PhotoItem`'s path-only reference & security-scoped bookmark lifecycle without copying media.
/// Full catalog wiring owned by `hydrogen-3` in Stage 3.
@MainActor
final class VideoItem: ObservableObject, CatalogMediaItem {
    let id: UUID
    @Published var url: URL
    var bookmarkData: Data?
    let importedAt: Date
    private var securityScopedURL: URL?
    private var lutSecurityScopedURL: URL?
    private var cachedLUTRef: VideoLUTReference?
    private var cachedLUTURL: URL?

    var filename: String { url.lastPathComponent }

    @Published var thumbnail: CGImage?
    @Published var metadata: VideoAssetMetadata?
    @Published var loadError: String?
    @Published var isMissing: Bool = false

    @Published var grade: VideoGradeSettings
    @Published var range: VideoClipRange
    @Published var rating: Int
    @Published var flag: PickFlag

    init(
        id: UUID = UUID(),
        url: URL,
        bookmarkData: Data? = nil,
        importedAt: Date = Date()
    ) {
        self.id = id
        self.url = url.standardizedFileURL
        self.bookmarkData = bookmarkData
        self.importedAt = importedAt
        self.grade = .default
        self.range = .full
        self.rating = 0
        self.flag = .none
    }

    init(
        record: CatalogVideoRecord,
        resolvedURL: URL,
        isMissing: Bool,
        securityScopedURL: URL?
    ) {
        self.id = record.id
        self.url = resolvedURL.standardizedFileURL
        self.bookmarkData = record.bookmarkData
        self.importedAt = record.importedAt
        self.securityScopedURL = securityScopedURL
        self.isMissing = isMissing
        self.metadata = record.metadata
        self.grade = record.grade
        self.range = record.range
        self.rating = max(0, min(5, record.rating))
        self.flag = record.flag
    }

    deinit {
        securityScopedURL?.stopAccessingSecurityScopedResource()
        lutSecurityScopedURL?.stopAccessingSecurityScopedResource()
    }

    var isEdited: Bool {
        !grade.isDefault || range != .full
    }

    /// Resolves and caches the clip's attached `.cube` LUT file URL.
    /// Re-resolves security-scoped bookmark ONLY when `grade.lut` changes (avoiding 60–120Hz IPC on LUT intensity drag).
    func resolveLUTURL() -> URL? {
        guard let ref = grade.lut else {
            if cachedLUTRef != nil {
                lutSecurityScopedURL?.stopAccessingSecurityScopedResource()
                lutSecurityScopedURL = nil
                cachedLUTRef = nil
                cachedLUTURL = nil
            }
            return nil
        }
        if ref == cachedLUTRef, let cachedLUTURL {
            return cachedLUTURL
        }
        let resolvedURL: URL
        if let bookmark = ref.bookmarkData,
           let resolved = CatalogStore.resolveBookmark(bookmark) {
            if resolved.isSecurityScoped {
                if lutSecurityScopedURL != resolved.url {
                    lutSecurityScopedURL?.stopAccessingSecurityScopedResource()
                    lutSecurityScopedURL = resolved.url.startAccessingSecurityScopedResource() ? resolved.url : nil
                }
            } else if let oldScoped = lutSecurityScopedURL {
                oldScoped.stopAccessingSecurityScopedResource()
                lutSecurityScopedURL = nil
            }
            resolvedURL = resolved.url.standardizedFileURL
        } else {
            if let oldScoped = lutSecurityScopedURL {
                oldScoped.stopAccessingSecurityScopedResource()
                lutSecurityScopedURL = nil
            }
            resolvedURL = URL(fileURLWithPath: ref.originalPath).standardizedFileURL
        }
        cachedLUTRef = ref
        cachedLUTURL = resolvedURL
        return resolvedURL
    }

    func updateOriginalLocation(
        url newURL: URL,
        bookmarkData newBookmark: Data?,
        securityScopedURL newScoped: URL?
    ) {
        if let oldScoped = securityScopedURL, oldScoped != newScoped {
            oldScoped.stopAccessingSecurityScopedResource()
        }
        self.url = newURL.standardizedFileURL
        self.bookmarkData = newBookmark
        self.securityScopedURL = newScoped
        self.isMissing = false
        self.loadError = nil
    }

    func toCatalogRecord() -> CatalogVideoRecord {
        CatalogVideoRecord(
            id: id,
            originalPath: url.standardizedFileURL.path,
            bookmarkData: bookmarkData,
            filename: filename,
            importedAt: importedAt,
            metadata: metadata,
            rating: rating,
            flag: flag,
            grade: grade,
            range: range
        )
    }
}
