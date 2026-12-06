import AppKit
import CoreImage
import EditEngine
import Foundation
import RawCore
import UniformTypeIdentifiers

@MainActor
final class ZoomController: ObservableObject {
    @Published var zoomScale: CGFloat = 1.0
    @Published var isPinchingZoom: Bool = false
    @Published var isZoomedTo100: Bool = false
    @Published var panOffset: CGSize = .zero
    var dragStartPan: CGSize = .zero
}

@MainActor
final class AppState: ObservableObject {
    @Published var photos: [PhotoItem] = []
    @Published var activePhotoID: UUID? {
        didSet {
            if !isRestoringCatalog && oldValue != activePhotoID {
                scheduleCatalogSave()
            }
        }
    }
    @Published var selectedPhotoIDs: Set<UUID> = []

    @Published var activeModule: AppModule = .library
    @Published var thumbnailSize: Double = 180 {
        didSet {
            if !isRestoringCatalog && abs(oldValue - thumbnailSize) > 0.5 {
                scheduleCatalogSave()
            }
        }
    }
    @Published var flagFilter: FlagFilter = .all {
        didSet {
            if !isRestoringCatalog && oldValue != flagFilter {
                scheduleCatalogSave()
            }
        }
    }
    @Published var minimumRating: Int = 0 {
        didSet {
            if !isRestoringCatalog && oldValue != minimumRating {
                scheduleCatalogSave()
            }
        }
    }

    @Published var isCropToolActive: Bool = false {
        didSet {
            if oldValue != isCropToolActive {
                if isCropToolActive {
                    resetZoom()
                }
                scheduleRender(immediatePreview: true)
            }
        }
    }
    let zoomState = ZoomController()
    var zoomScale: CGFloat {
        get { zoomState.zoomScale }
        set { zoomState.zoomScale = newValue }
    }
    var isPinchingZoom: Bool {
        get { zoomState.isPinchingZoom }
        set { zoomState.isPinchingZoom = newValue }
    }
    var isZoomedTo100: Bool {
        get { zoomState.isZoomedTo100 }
        set {
            let oldValue = zoomState.isZoomedTo100
            zoomState.isZoomedTo100 = newValue
            if oldValue != newValue {
                if newValue && activeModule == .develop && !isCropToolActive {
                    if zoomState.zoomScale <= 1.01 {
                        zoomState.zoomScale = computed100PercentZoomScale()
                    }
                    scheduleFullQualityRefine(immediate: true)
                } else if !newValue {
                    fullRenderTask?.cancel()
                    fullRenderTask = nil
                    panRefineTask?.cancel()
                    panRefineTask = nil
                    viewportTile = nil
                    if !zoomState.isPinchingZoom && zoomState.zoomScale > 1.01 {
                        zoomState.zoomScale = 1.0
                        zoomState.panOffset = .zero
                        zoomState.dragStartPan = .zero
                    }
                }
            }
        }
    }
    @Published var showBeforeAfter: Bool = false {
        didSet {
            if oldValue != showBeforeAfter {
                scheduleRender(immediatePreview: true)
            }
        }
    }
    @Published var showShadowClipping: Bool = false {
        didSet {
            if oldValue != showShadowClipping {
                refreshDisplayOverlay()
            }
        }
    }
    @Published var showHighlightClipping: Bool = false {
        didSet {
            if oldValue != showHighlightClipping {
                refreshDisplayOverlay()
            }
        }
    }
    @Published var areSidebarsHidden: Bool = false
    @Published var isFullscreenPreview: Bool = false
    @Published var autoAdvanceEnabled: Bool = false
    @Published var isMaskingMode: Bool = false {
        didSet {
            if oldValue != isMaskingMode {
                if isMaskingMode && selectedMaskID == nil {
                    selectedMaskID = activePhoto?.settings.masks.first?.id
                }
                refreshDisplayOverlay()
            }
        }
    }
    @Published var selectedMaskID: UUID? {
        didSet {
            if oldValue != selectedMaskID {
                refreshDisplayOverlay()
            }
        }
    }
    @Published var hoveredMaskID: UUID? {
        didSet {
            if oldValue != hoveredMaskID {
                refreshDisplayOverlay()
            }
        }
    }
    @Published var showMaskOverlay: Bool = false {
        didSet {
            if oldValue != showMaskOverlay {
                refreshDisplayOverlay()
            }
        }
    }
    @Published var isGeneratingMask: Bool = false
    @Published var lensProfiles: [LensProfile] = []

    @Published var copiedSettings: EditSettings?
    @Published var isExportSheetPresented: Bool = false
    @Published var workspaceDirectory: URL?
    @Published var isWorkspaceSetupPresented: Bool = false
    @Published var pendingDeletePhotos: [PhotoItem] = []
    @Published var pendingDeleteTitle: String = ""
    @Published var isDeleteConfirmationPresented: Bool = false
    @Published var isImporting: Bool = false
    @Published var statusMessage: String?

    private static let workspaceDefaultsKey = "RawLab.workspaceDirectoryPath"
    private static let workspaceBookmarkDefaultsKey = "RawLab.workspaceDirectoryBookmark"
    private var workspaceSecurityScopedURL: URL?
    private var pendingImportURLs: [URL]?
    private var pendingOpenImportPanel: Bool = false

    // Develop render outputs
    struct ViewportTile {
        let photoID: UUID
        let fingerprint: String
        let image: CGImage
        let normalizedRect: CGRect
    }

    @Published var renderedImage: CGImage? {
        didSet {
            if activeRubylithMask != nil || showShadowClipping || showHighlightClipping {
                refreshDisplayOverlay()
            } else if overlayRenderedImage != nil {
                overlayRenderedImage = nil
            }
        }
    }
    @Published var overlayRenderedImage: CGImage?
    @Published var renderedImageSize: CGSize = .zero
    @Published var viewportTile: ViewportTile?
    @Published var isRendering: Bool = false
    @Published var histogram: Histogram?

    var activeRubylithMask: MaskLayer? {
        guard activeModule == .develop,
              !isCropToolActive,
              !showBeforeAfter,
              !isDraggingSlider,
              let photo = activePhoto else {
            return nil
        }
        if let hid = hoveredMaskID,
           let hovered = photo.settings.masks.first(where: { $0.id == hid }) {
            return hovered
        }
        if showMaskOverlay {
            if let sid = selectedMaskID,
               let selected = photo.settings.masks.first(where: { $0.id == sid }) {
                return selected
            }
            return photo.settings.masks.first(where: \.isEnabled) ?? photo.settings.masks.first
        }
        return nil
    }

    var displayedCanvasImage: CGImage? {
        (activeRubylithMask != nil || showShadowClipping || showHighlightClipping)
            ? (overlayRenderedImage ?? renderedImage)
            : renderedImage
    }

    // Canvas geometry updated from DevelopView
    var canvasPointSize: CGSize = CGSize(width: 1200, height: 800)
    var canvasPixelSize: CGSize = CGSize(width: 1200, height: 800) {
        didSet {
            if abs(oldValue.width - canvasPixelSize.width) > 40 ||
                abs(oldValue.height - canvasPixelSize.height) > 40 {
                if activeModule == .develop {
                    scheduleRender(immediatePreview: false)
                }
            }
        }
    }

    private struct PendingRenderRequest {
        let photo: PhotoItem
        let settings: EditSettings
        let uncropped: Bool
        let maxPixelSize: Int
        let isInteractiveDrag: Bool
        let generation: UInt64
    }

    private struct FullQualityKey: Equatable {
        let photoID: UUID
        let settings: EditSettings
        let showBeforeAfter: Bool
    }

    private struct PreviewCacheKey: Hashable {
        let photoID: UUID
        let fingerprint: String
    }

    private let standardPreviewLRU = LRUCache<PreviewCacheKey, CGImage>(capacity: 10)
    private let fullPreviewLRU = LRUCache<PreviewCacheKey, CGImage>(capacity: 4)
    private let halfDecodeLRU = LRUCache<UUID, PhotoItem>(capacity: 8)
    private let fullDecodeLRU = LRUCache<UUID, PhotoItem>(capacity: 4)

    private var dragBaselineSettings: EditSettings?
    private var isDraggingSlider: Bool = false
    private var pendingRenderRequest: PendingRenderRequest?
    private var isPreviewRenderInFlight: Bool = false
    private var previewLoopTask: Task<Void, Never>?
    private var previewLoopID: UUID?
    private var fullRenderTask: Task<Void, Never>?
    private var panRefineTask: Task<Void, Never>?
    private var prefetchTask: Task<Void, Never>?
    private var overlayTask: Task<Void, Never>?
    private var maskGenerationTask: Task<Void, Never>?
    private var fullQualityRenderedKey: FullQualityKey?
    private var renderGeneration: UInt64 = 0
    private var lastHistogramTime: CFAbsoluteTime = 0
    private var sidecarSaveTasks: [UUID: Task<Void, Never>] = [:]
    private var catalogSaveTask: Task<Void, Never>?
    private var isRestoringCatalog: Bool = false
    private var statusClearTask: Task<Void, Never>?
    private var loadingQueueTask: Task<Void, Never>?

    init() {
        var resolvedDir: URL?
        if let bookmark = UserDefaults.standard.data(forKey: Self.workspaceBookmarkDefaultsKey),
           let resolved = CatalogStore.resolveBookmark(bookmark) {
            if resolved.isSecurityScoped, resolved.url.startAccessingSecurityScopedResource() {
                self.workspaceSecurityScopedURL = resolved.url
            }
            resolvedDir = resolved.url
        } else if let savedPath = UserDefaults.standard.string(forKey: Self.workspaceDefaultsKey) {
            resolvedDir = URL(fileURLWithPath: savedPath, isDirectory: true)
        }

        if let url = resolvedDir {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                let standardized = url.standardizedFileURL
                self.workspaceDirectory = standardized
                SidecarStore.storageDirectory = standardized
                reloadLensProfiles(from: standardized)
                loadCatalog(from: standardized)
                return
            }
        }

        UserDefaults.standard.removeObject(forKey: Self.workspaceDefaultsKey)
        UserDefaults.standard.removeObject(forKey: Self.workspaceBookmarkDefaultsKey)
        SidecarStore.storageDirectory = nil
        reloadLensProfiles(from: nil)
    }

    deinit {
        workspaceSecurityScopedURL?.stopAccessingSecurityScopedResource()
    }

    var hasValidWorkspaceDirectory: Bool {
        guard let dir = workspaceDirectory else { return false }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir) && isDir.boolValue
    }

    var needsFullQuality: Bool {
        isZoomedTo100 || zoomScale > 1.25
    }

    func computed100PercentZoomScale() -> CGFloat {
        let backingScale = NSScreen.main?.backingScaleFactor ?? 2.0
        let canvasPtsW = max(1, canvasPixelSize.width / backingScale - 40)
        let canvasPtsH = max(1, canvasPixelSize.height / backingScale - 40)

        let imgSize: CGSize = {
            if let native = effectiveNativeSize(for: activePhoto) {
                let turns = ((activePhoto?.settings.crop.quarterTurns ?? 0) % 4 + 4) % 4
                let oriented = (turns % 2 == 1) ? CGSize(width: native.height, height: native.width) : native
                let rect = activePhoto?.settings.crop.rect ?? CGRect(x: 0, y: 0, width: 1, height: 1)
                return CGSize(
                    width: max(1, oriented.width * rect.width),
                    height: max(1, oriented.height * rect.height)
                )
            }
            if renderedImageSize.width > 0, renderedImageSize.height > 0 {
                return renderedImageSize
            }
            return CGSize(width: 1200, height: 800)
        }()

        let fitScale = min(canvasPtsW / imgSize.width, canvasPtsH / imgSize.height)
        let fitPtsW = max(1, imgSize.width * fitScale)
        let nativePtsW = imgSize.width / backingScale
        let ratio = nativePtsW / fitPtsW
        if !ratio.isFinite { return 2.0 }
        return max(1.0, min(8.0, ratio))
    }

    func zoomIn() {
        guard activeModule == .develop, !isCropToolActive else { return }
        isZoomedTo100 = false
        let next = max(1.0, min(8.0, zoomState.zoomScale * 1.25))
        zoomState.zoomScale = next
        if next > 1.25 {
            scheduleFullQualityRefine(immediate: false, delayMilliseconds: 400)
        }
    }

    func zoomOut() {
        guard activeModule == .develop, !isCropToolActive else { return }
        isZoomedTo100 = false
        let next = zoomState.zoomScale / 1.25
        if next <= 1.03 {
            resetZoom()
        } else {
            zoomState.zoomScale = next
            if next > 1.25 {
                scheduleFullQualityRefine(immediate: false, delayMilliseconds: 400)
            }
        }
    }

    func resetZoom() {
        fullRenderTask?.cancel()
        fullRenderTask = nil
        panRefineTask?.cancel()
        panRefineTask = nil
        viewportTile = nil
        zoomState.isPinchingZoom = false
        if zoomState.zoomScale != 1.0 {
            zoomState.zoomScale = 1.0
        }
        if zoomState.panOffset != .zero {
            zoomState.panOffset = .zero
        }
        zoomState.dragStartPan = .zero
        if zoomState.isZoomedTo100 {
            zoomState.isZoomedTo100 = false
        }
    }

    func toggleFitOr100() {
        guard activeModule == .develop, !isCropToolActive else { return }
        if zoomState.isZoomedTo100 || zoomState.zoomScale > 1.01 {
            resetZoom()
        } else {
            zoomState.zoomScale = computed100PercentZoomScale()
            isZoomedTo100 = true
        }
    }

    func setZoomScaleFromPinch(_ newScale: CGFloat, phaseEnded: Bool) {
        guard activeModule == .develop, !isCropToolActive, newScale.isFinite else { return }
        let clamped = max(1.0, min(8.0, newScale))
        if clamped <= 1.005 {
            zoomState.isPinchingZoom = !phaseEnded
            if phaseEnded {
                resetZoom()
            } else {
                if zoomState.isZoomedTo100 { zoomState.isZoomedTo100 = false }
                if zoomState.zoomScale != 1.0 { zoomState.zoomScale = 1.0 }
                if zoomState.panOffset != .zero { zoomState.panOffset = .zero }
                zoomState.dragStartPan = .zero
            }
            return
        }

        zoomState.isPinchingZoom = !phaseEnded
        if zoomState.isZoomedTo100 {
            zoomState.isZoomedTo100 = false
        }
        zoomState.zoomScale = clamped

        if phaseEnded && clamped > 1.25 {
            scheduleFullQualityRefine(immediate: false, delayMilliseconds: 250)
        } else if !phaseEnded {
            cancelPrefetch()
            fullRenderTask?.cancel()
            fullRenderTask = nil
            panRefineTask?.cancel()
            panRefineTask = nil
        }
    }

    func scheduleViewportPanRefine(delayMilliseconds: Int = 90) {
        guard activeModule == .develop,
              !isCropToolActive,
              !isDraggingSlider,
              !isPinchingZoom,
              needsFullQuality,
              let photo = activePhoto else { return }

        let effectiveSettings = showBeforeAfter ? EditSettings.default : photo.settings
        let fullKey = FullQualityKey(
            photoID: photo.id,
            settings: effectiveSettings,
            showBeforeAfter: showBeforeAfter
        )
        if fullQualityRenderedKey == fullKey && viewportTile == nil && renderedImage != nil {
            return
        }

        panRefineTask?.cancel()
        panRefineTask = Task { [weak self] in
            if delayMilliseconds > 0 {
                do {
                    try await Task.sleep(for: .milliseconds(delayMilliseconds))
                } catch {
                    return
                }
            }
            guard let self, !Task.isCancelled else { return }
            self.scheduleFullQualityRefine(immediate: true)
        }
    }

    var activePhoto: PhotoItem? {
        guard let id = activePhotoID else { return nil }
        return photos.first(where: { $0.id == id })
    }

    var filteredPhotos: [PhotoItem] {
        photos.filter { photo in
            if photo.rating < minimumRating { return false }
            switch flagFilter {
            case .all: return true
            case .picked: return photo.flag == .pick
            case .unflagged: return photo.flag == .none
            case .rejected: return photo.flag == .reject
            }
        }
    }

    var targetPhotosForBatchAction: [PhotoItem] {
        if activeModule == .library && !selectedPhotoIDs.isEmpty {
            return photos.filter { selectedPhotoIDs.contains($0.id) }
        }
        if let active = activePhoto {
            return [active]
        }
        return []
    }

    var exportTargets: [PhotoItem] {
        let selected = photos.filter { selectedPhotoIDs.contains($0.id) }
        if !selected.isEmpty { return selected }
        if let active = activePhoto { return [active] }
        return []
    }

    var rejectedPhotos: [PhotoItem] {
        photos.filter { $0.flag == .reject }
    }

    var hasRejectedPhotos: Bool {
        photos.contains { $0.flag == .reject }
    }

    func contextTargets(for photo: PhotoItem) -> [PhotoItem] {
        if selectedPhotoIDs.contains(photo.id) {
            let selected = photos.filter { selectedPhotoIDs.contains($0.id) }
            if !selected.isEmpty { return selected }
        }
        return [photo]
    }

    // MARK: - Workspace Data Folder

    func setWorkspaceDirectory(_ url: URL) throws {
        let standardized = url.standardizedFileURL
        try CatalogStore.prepareCatalogDirectory(standardized)

        if let oldScoped = workspaceSecurityScopedURL, oldScoped != standardized {
            oldScoped.stopAccessingSecurityScopedResource()
            workspaceSecurityScopedURL = nil
        }

        SidecarStore.storageDirectory = standardized
        workspaceDirectory = standardized
        reloadLensProfiles(from: standardized)
        UserDefaults.standard.set(standardized.path, forKey: Self.workspaceDefaultsKey)
        if let bookmark = CatalogStore.createBookmark(for: standardized) {
            UserDefaults.standard.set(bookmark, forKey: Self.workspaceBookmarkDefaultsKey)
        }
        loadCatalog(from: standardized)
    }

    func loadCatalog(from directory: URL) {
        catalogSaveTask?.cancel()
        catalogSaveTask = nil
        for (_, task) in sidecarSaveTasks {
            task.cancel()
        }
        sidecarSaveTasks.removeAll()
        maskGenerationTask?.cancel()
        maskGenerationTask = nil
        isGeneratingMask = false
        cancelRenders()
        clearAllLRUCaches()
        resetZoom()
        showBeforeAfter = false
        fullQualityRenderedKey = nil
        viewportTile = nil
        overlayRenderedImage = nil
        renderedImage = nil
        renderedImageSize = .zero
        histogram = nil
        isCropToolActive = false
        selectedMaskID = nil
        hoveredMaskID = nil
        showMaskOverlay = false
        isMaskingMode = false

        isRestoringCatalog = true
        defer { isRestoringCatalog = false }

        do {
            if let doc = try CatalogStore.load(from: directory) {
                flagFilter = FlagFilter(rawValue: doc.filterState.flagFilter) ?? .all
                minimumRating = max(0, min(5, doc.filterState.minimumRating))
                thumbnailSize = max(120, min(340, doc.filterState.thumbnailSize))

                let fm = FileManager.default
                var restoredItems: [PhotoItem] = []
                restoredItems.reserveCapacity(doc.photos.count)
                var seenPaths = Set<String>()

                for var record in doc.photos {
                    var resolvedURL = URL(fileURLWithPath: record.originalPath).standardizedFileURL
                    var scopedURL: URL?

                    if let bookmark = record.bookmarkData,
                       let resolved = CatalogStore.resolveBookmark(bookmark) {
                        if resolved.isSecurityScoped && resolved.url.startAccessingSecurityScopedResource() {
                            scopedURL = resolved.url
                        }
                        resolvedURL = resolved.url.standardizedFileURL
                        if resolved.isStale, fm.fileExists(atPath: resolvedURL.path),
                           let refreshed = CatalogStore.createBookmark(for: resolvedURL) {
                            record.bookmarkData = refreshed
                        }
                    }

                    let stdPath = resolvedURL.path
                    guard !seenPaths.contains(stdPath) else { continue }
                    seenPaths.insert(stdPath)

                    let exists = fm.fileExists(atPath: stdPath)
                    let item = PhotoItem(
                        record: record,
                        resolvedURL: resolvedURL,
                        isMissing: !exists,
                        securityScopedURL: scopedURL
                    )
                    item.thumbnail = CatalogStore.loadThumbnail(for: item.id, in: directory)
                    restoredItems.append(item)
                }

                photos = restoredItems
                if let savedActive = doc.activePhotoID,
                   restoredItems.contains(where: { $0.id == savedActive }) {
                    activePhotoID = savedActive
                } else {
                    activePhotoID = restoredItems.first?.id
                }
                if let activePhotoID {
                    selectedPhotoIDs = [activePhotoID]
                } else {
                    selectedPhotoIDs = []
                }

                if activeModule == .develop && activePhotoID != nil {
                    scheduleRender(immediatePreview: true)
                }
                if !restoredItems.isEmpty {
                    loadItemsInBackground(restoredItems)
                }

                let missingCount = restoredItems.filter(\.isMissing).count
                if restoredItems.isEmpty {
                    showToast("Opened empty catalog: \(directory.lastPathComponent)")
                } else if missingCount > 0 {
                    showToast("Restored \(restoredItems.count) photo(s) (\(missingCount) missing)")
                } else {
                    showToast("Restored \(restoredItems.count) photo(s) from \(directory.lastPathComponent)")
                }
            } else {
                photos = []
                activePhotoID = nil
                selectedPhotoIDs = []
                flagFilter = .all
                minimumRating = 0
                thumbnailSize = 180
                try? CatalogStore.save(CatalogDocument(), to: directory)
                showToast("Initialized catalog in \(directory.lastPathComponent)")
            }
        } catch {
            photos = []
            activePhotoID = nil
            selectedPhotoIDs = []
            showToast("Failed to load catalog: \(error.localizedDescription)")
        }
    }

    func completeWorkspaceSetup(with url: URL) throws {
        try setWorkspaceDirectory(url)
        isWorkspaceSetupPresented = false
        let urlsToImport = pendingImportURLs
        let shouldOpenPanel = pendingOpenImportPanel
        pendingImportURLs = nil
        pendingOpenImportPanel = false

        if let urlsToImport, !urlsToImport.isEmpty {
            importURLs(urlsToImport)
        } else if shouldOpenPanel {
            importViaPanel()
        }
    }

    func cancelWorkspaceSetup() {
        pendingImportURLs = nil
        pendingOpenImportPanel = false
        isWorkspaceSetupPresented = false
    }

    func presentWorkspaceFolderOpenPanel() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Select or Create RawLab Data Folder"
        panel.prompt = "Use Folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if let current = workspaceDirectory {
            panel.directoryURL = current.deletingLastPathComponent()
        }
        return panel.runModal() == .OK ? panel.url : nil
    }

    func chooseWorkspaceDirectoryViaPanel() {
        guard let url = presentWorkspaceFolderOpenPanel() else { return }
        do {
            try setWorkspaceDirectory(url)
        } catch {
            showToast("Failed to set data folder: \(error.localizedDescription)")
        }
    }

    func revealWorkspaceDirectoryInFinder() {
        guard let dir = workspaceDirectory else { return }
        NSWorkspace.shared.activateFileViewerSelecting([dir])
    }

    // MARK: - Import

    func importViaPanel() {
        if !hasValidWorkspaceDirectory {
            workspaceDirectory = nil
            SidecarStore.storageDirectory = nil
            pendingImportURLs = nil
            pendingOpenImportPanel = true
            isWorkspaceSetupPresented = true
            return
        }

        let panel = NSOpenPanel()
        panel.title = "Import Photos or Folder"
        panel.prompt = "Import"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false

        if panel.runModal() == .OK {
            importURLs(panel.urls)
        }
    }

    func importURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if !hasValidWorkspaceDirectory {
            workspaceDirectory = nil
            SidecarStore.storageDirectory = nil
            pendingOpenImportPanel = false
            pendingImportURLs = urls
            isWorkspaceSetupPresented = true
            return
        }
        isImporting = true

        Task {
            let discoveredEntries: [(url: URL, bookmark: Data?)] = await Task.detached(priority: .userInitiated) {
                Self.discoverSupportedFiles(from: urls).map { fileURL in
                    let standardized = fileURL.standardizedFileURL
                    return (standardized, CatalogStore.createBookmark(for: standardized))
                }
            }.value

            var existingByPath: [String: PhotoItem] = [:]
            for item in photos {
                existingByPath[item.url.standardizedFileURL.path] = item
            }

            var newlyAdded: [PhotoItem] = []
            var relinkedMissing: [PhotoItem] = []
            var skippedDuplicates = 0
            var seenBatchPaths = Set<String>()

            for entry in discoveredEntries {
                let path = entry.url.path
                guard !seenBatchPaths.contains(path) else { continue }
                seenBatchPaths.insert(path)

                if let existing = existingByPath[path] {
                    if existing.isMissing {
                        existing.updateOriginalLocation(
                            url: entry.url,
                            bookmarkData: entry.bookmark ?? existing.bookmarkData,
                            securityScopedURL: nil
                        )
                        relinkedMissing.append(existing)
                    } else {
                        skippedDuplicates += 1
                    }
                } else {
                    let item = PhotoItem(url: entry.url, bookmarkData: entry.bookmark)
                    newlyAdded.append(item)
                    existingByPath[path] = item
                }
            }

            if !newlyAdded.isEmpty {
                photos.append(contentsOf: newlyAdded)
                if activePhotoID == nil, let first = newlyAdded.first {
                    activePhotoID = first.id
                    selectedPhotoIDs = [first.id]
                }
            }

            let itemsToLoad = newlyAdded + relinkedMissing
            if !itemsToLoad.isEmpty {
                scheduleCatalogSave()
                loadItemsInBackground(itemsToLoad)
            }

            if !newlyAdded.isEmpty {
                let dupNote = skippedDuplicates > 0 ? " (\(skippedDuplicates) duplicate skipped)" : ""
                showToast("Imported \(newlyAdded.count) photo\(newlyAdded.count == 1 ? "" : "s")\(dupNote)")
            } else if !relinkedMissing.isEmpty {
                showToast("Relinked \(relinkedMissing.count) photo\(relinkedMissing.count == 1 ? "" : "s")")
            } else if skippedDuplicates > 0 {
                showToast("Already in catalog (\(skippedDuplicates) skipped)")
            } else if discoveredEntries.isEmpty {
                showToast("No supported image files found")
            }

            isImporting = false
        }
    }

    func relocateMissingPhoto(_ item: PhotoItem) {
        let panel = NSOpenPanel()
        panel.title = "Locate Original Photo \"\(item.filename)\""
        panel.prompt = "Locate"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        let parentDir = item.url.deletingLastPathComponent()
        if FileManager.default.fileExists(atPath: parentDir.path) {
            panel.directoryURL = parentDir
        }

        guard panel.runModal() == .OK, let selectedURL = panel.url else { return }
        let standardized = selectedURL.standardizedFileURL
        guard SupportedFormats.isSupported(standardized) else {
            showToast("Unsupported image format: \(standardized.pathExtension)")
            return
        }

        let newBookmark = CatalogStore.createBookmark(for: standardized)
        item.updateOriginalLocation(url: standardized, bookmarkData: newBookmark, securityScopedURL: nil)
        item.thumbnail = nil
        scheduleCatalogSave()
        loadItemsInBackground([item])
        if item.id == activePhotoID && activeModule == .develop {
            scheduleRender(immediatePreview: true)
        }
        showToast("Relocated: \(item.filename)")
    }

    private nonisolated static func discoverSupportedFiles(from inputURLs: [URL]) -> [URL] {
        let fm = FileManager.default
        var results: [URL] = []

        for url in inputURLs {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                if let enumerator = fm.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isRegularFileKey, .isHiddenKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                ) {
                    for case let fileURL as URL in enumerator {
                        if SupportedFormats.isSupported(fileURL) {
                            results.append(fileURL)
                        }
                    }
                }
            } else if SupportedFormats.isSupported(url) {
                results.append(url)
            }
        }

        return results.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }

    private func loadItemsInBackground(_ items: [PhotoItem]) {
        Task {
            await withTaskGroup(of: Void.self) { group in
                var iterator = items.makeIterator()
                let maxConcurrent = 4

                for _ in 0..<maxConcurrent {
                    guard let next = iterator.next() else { break }
                    group.addTask { [weak self] in
                        await self?.loadSingleItemMetadataAndThumbnail(next)
                    }
                }

                while await group.next() != nil {
                    if let next = iterator.next() {
                        group.addTask { [weak self] in
                            await self?.loadSingleItemMetadataAndThumbnail(next)
                        }
                    }
                }
            }
        }
    }

    private func loadSingleItemMetadataAndThumbnail(_ item: PhotoItem) async {
        let url = item.url
        let photoID = item.id
        let workspaceDir = workspaceDirectory
        let existingThumb = item.thumbnail

        let diskThumb: CGImage? = if existingThumb == nil, let workspaceDir {
            await Task.detached(priority: .userInitiated) {
                CatalogStore.loadThumbnail(for: photoID, in: workspaceDir)
            }.value
        } else {
            existingThumb
        }

        if item.thumbnail == nil, let diskThumb {
            item.thumbnail = diskThumb
        }

        let fileExists = FileManager.default.fileExists(atPath: url.path)
        guard fileExists else {
            item.isMissing = true
            item.source = nil
            item.pipeline = nil
            item.loadError = nil
            return
        }

        item.isMissing = false
        let needsThumbnailGeneration = (diskThumb == nil)

        async let thumbTask: CGImage? = needsThumbnailGeneration
            ? ThumbnailService.thumbnail(for: url, maxPixelSize: 480)
            : diskThumb

        async let sourceAndSidecarTask: (RawImageSource?, SidecarDocument?, String?) = Task.detached(priority: .utility) {
            let sidecar = SidecarStore.load(for: url)
            do {
                let src = try RawImageSource(url: url)
                return (src, sidecar, nil)
            } catch {
                return (nil, sidecar, error.localizedDescription)
            }
        }.value

        let thumb = await thumbTask
        let (src, sidecar, errorMessage) = await sourceAndSidecarTask

        if let thumb {
            item.thumbnail = thumb
            if needsThumbnailGeneration, let workspaceDir {
                Task.detached(priority: .utility) {
                    try? CatalogStore.saveThumbnail(thumb, for: photoID, in: workspaceDir)
                }
            }
        }

        let isPristine = (item.history.count == 1 && item.settings.isDefault && item.rating == 0 && item.flag == .none)
        if let sidecar, isPristine {
            item.applyLoadedSidecar(sidecar)
        }
        if let src {
            item.source = src
            item.metadata = src.metadata
            item.pipeline = EditPipeline(source: src)
            item.loadError = nil
        } else if let errorMessage {
            item.loadError = errorMessage
        }

        scheduleCatalogSave()

        if item.id == activePhotoID && activeModule == .develop {
            scheduleRender(immediatePreview: true)
        }
    }

    func ensureSourceLoaded(for item: PhotoItem) async -> EditPipeline? {
        if let pipeline = item.pipeline {
            return pipeline
        }
        let url = item.url
        guard FileManager.default.fileExists(atPath: url.path) else {
            item.isMissing = true
            item.source = nil
            item.pipeline = nil
            return nil
        }

        item.isMissing = false
        let result: (RawImageSource?, SidecarDocument?, String?) = await Task.detached(priority: .userInitiated) {
            let sidecar = SidecarStore.load(for: url)
            do {
                let src = try RawImageSource(url: url)
                return (src, sidecar, nil)
            } catch {
                return (nil, sidecar, error.localizedDescription)
            }
        }.value

        let isPristine = (item.history.count == 1 && item.settings.isDefault && item.rating == 0 && item.flag == .none)
        if let sidecar = result.1, isPristine {
            item.applyLoadedSidecar(sidecar)
        }
        if let src = result.0 {
            item.source = src
            item.metadata = src.metadata
            let pipeline = EditPipeline(source: src)
            item.pipeline = pipeline
            item.loadError = nil
            return pipeline
        } else {
            item.loadError = result.2 ?? "Unable to decode photo"
            return nil
        }
    }

    // MARK: - Selection & Navigation

    func selectPhoto(_ item: PhotoItem, commandDown: Bool = false, shiftDown: Bool = false) {
        let list = filteredPhotos
        if shiftDown, let anchorID = activePhotoID,
           let anchorIndex = list.firstIndex(where: { $0.id == anchorID }),
           let targetIndex = list.firstIndex(where: { $0.id == item.id }) {
            let range = min(anchorIndex, targetIndex)...max(anchorIndex, targetIndex)
            let rangeIDs = list[range].map(\.id)
            selectedPhotoIDs.formUnion(rangeIDs)
            activePhotoID = item.id
        } else if commandDown {
            if selectedPhotoIDs.contains(item.id) {
                selectedPhotoIDs.remove(item.id)
                if activePhotoID == item.id {
                    activePhotoID = selectedPhotoIDs.first ?? item.id
                }
            } else {
                selectedPhotoIDs.insert(item.id)
                activePhotoID = item.id
            }
        } else {
            selectedPhotoIDs = [item.id]
            activePhotoID = item.id
        }

        onActivePhotoChanged()
    }

    func openInDevelop(_ item: PhotoItem) {
        if !selectedPhotoIDs.contains(item.id) {
            selectedPhotoIDs = [item.id]
        }
        let photoChanged = activePhotoID != item.id
        activePhotoID = item.id
        if activeModule == .develop && photoChanged {
            onActivePhotoChanged()
        } else {
            setModule(.develop)
        }
    }

    func setModule(_ module: AppModule) {
        guard activeModule != module else { return }
        activeModule = module
        if module == .develop {
            cancelRenders()
            resetZoom()
            showBeforeAfter = false
            fullQualityRenderedKey = nil
            viewportTile = nil
            renderedImage = nil
            renderedImageSize = .zero
            histogram = nil
            if activePhotoID == nil, let first = filteredPhotos.first ?? photos.first {
                activePhotoID = first.id
                selectedPhotoIDs = [first.id]
            }
            if let photo = activePhoto {
                presentImmediateCachedPreviewIfAvailable(for: photo)
            }
            scheduleRender(immediatePreview: true)
        } else {
            isCropToolActive = false
            isFullscreenPreview = false
            hoveredMaskID = nil
            showMaskOverlay = false
            overlayRenderedImage = nil
            resetZoom()
            cancelRenders()
        }
    }

    func selectNextPhoto() {
        let list = filteredPhotos.isEmpty ? photos : filteredPhotos
        guard !list.isEmpty else { return }
        guard let currentID = activePhotoID,
              let idx = list.firstIndex(where: { $0.id == currentID }) else {
            if let first = list.first {
                selectPhoto(first)
            }
            return
        }
        let nextIdx = min(idx + 1, list.count - 1)
        if nextIdx != idx {
            selectPhoto(list[nextIdx])
        }
    }

    func selectPreviousPhoto() {
        let list = filteredPhotos.isEmpty ? photos : filteredPhotos
        guard !list.isEmpty else { return }
        guard let currentID = activePhotoID,
              let idx = list.firstIndex(where: { $0.id == currentID }) else {
            if let first = list.first {
                selectPhoto(first)
            }
            return
        }
        let prevIdx = max(idx - 1, 0)
        if prevIdx != idx {
            selectPhoto(list[prevIdx])
        }
    }

    private func onActivePhotoChanged() {
        dragBaselineSettings = nil
        isDraggingSlider = false
        cancelRenders()
        resetZoom()
        showBeforeAfter = false
        fullQualityRenderedKey = nil
        viewportTile = nil
        hoveredMaskID = nil
        showMaskOverlay = false
        selectedMaskID = activePhoto?.settings.masks.first?.id
        if activeModule == .develop {
            histogram = nil
            if let photo = activePhoto {
                presentImmediateCachedPreviewIfAvailable(for: photo)
            } else {
                renderedImage = nil
                renderedImageSize = .zero
            }
            scheduleRender(immediatePreview: true)
        }
    }

    // MARK: - Lens Profiles

    func reloadLensProfiles(from directory: URL?) {
        LensProfileManager.shared.reload(from: directory)
        lensProfiles = LensProfileManager.shared.allProfiles
    }

    func activeLensProfileSummary(for photo: PhotoItem) -> String {
        guard photo.settings.lensCorrection else { return "Disabled" }
        let supportsBuiltInRAW = (photo.source?.mode == .nativeRAW) && (photo.source?.usesAppleCIRAW == true)
        guard let match = LensProfileManager.shared.resolveMatch(
            for: photo.metadata,
            preferredProfileID: photo.settings.lensProfileID,
            supportsBuiltInRAW: supportsBuiltInRAW,
            usingCustomProfiles: lensProfiles
        ) else {
            return photo.settings.lensProfileID == LensProfileManager.disabledProfileID
                ? "None"
                : "No Matching Profile"
        }

        if match.profile.source == .builtInRAW {
            return "Built-in RAW Profile"
        }
        let prefix = match.isAutoMatched ? "Auto: " : ""
        return "\(prefix)\(match.profile.displayName) (\(match.profile.source.badgeLabel))"
    }

    func importLensProfileViaPanel() {
        guard let dir = workspaceDirectory, hasValidWorkspaceDirectory else {
            showToast("Please select a RawLab Data folder first")
            return
        }

        let panel = NSOpenPanel()
        panel.title = "Import Adobe .lcp or Lensfun XML Profiles"
        panel.prompt = "Import"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        var allowed: [UTType] = [.xml, .folder]
        if let lcpType = UTType(filenameExtension: "lcp") {
            allowed.insert(lcpType, at: 0)
        }
        panel.allowedContentTypes = allowed

        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }

        do {
            let count = try LensProfileManager.shared.importProfiles(from: panel.urls, into: dir)
            lensProfiles = LensProfileManager.shared.allProfiles
            if count > 0 {
                clearAllLRUCaches()
                fullQualityRenderedKey = nil
                if activeModule == .develop {
                    scheduleRender(immediatePreview: true)
                }
                showToast("Imported \(count) lens profile file\(count == 1 ? "" : "s")")
            } else {
                showToast("No valid .lcp or Lensfun XML profiles found")
            }
        } catch {
            showToast("Failed to import profile: \(error.localizedDescription)")
        }
    }

    // MARK: - Rating, Flag & Creator Quick Modes

    func toggleMaskingMode() {
        guard activeModule == .develop else { return }
        isMaskingMode.toggle()
        if isMaskingMode && areSidebarsHidden {
            areSidebarsHidden = false
        }
        if isMaskingMode {
            if let photo = activePhoto,
               selectedMaskID == nil || !photo.settings.masks.contains(where: { $0.id == selectedMaskID }) {
                selectedMaskID = photo.settings.masks.first?.id
            }
        }
    }

    func toggleMaskOverlay() {
        guard activeModule == .develop else { return }
        showMaskOverlay.toggle()
        if let photo = activePhoto, !photo.settings.masks.isEmpty {
            showToast(showMaskOverlay ? "Mask Overlay: On" : "Mask Overlay: Off")
        } else {
            showToast("Mask Overlay: \(showMaskOverlay ? "On" : "Off")")
        }
    }

    func createMask(kind: MaskKind) {
        guard activeModule == .develop, let photo = activePhoto, !photo.isMissing else {
            showToast("Select an online photo in Develop to create a mask")
            return
        }
        guard !isGeneratingMask else { return }

        maskGenerationTask?.cancel()
        isGeneratingMask = true
        isMaskingMode = true
        if areSidebarsHidden { areSidebarsHidden = false }

        let targetPhotoID = photo.id
        let workspaceDir = self.workspaceDirectory
        let existingCount = photo.settings.masks.filter { $0.kind == kind }.count
        let layerName = existingCount == 0 ? kind.defaultName : "\(kind.defaultName) \(existingCount + 1)"

        maskGenerationTask = Task { [weak self] in
            guard let self else { return }
            defer { self.isGeneratingMask = false }

            guard let pipeline = await self.ensureSourceLoaded(for: photo) else {
                self.showToast("Unable to load photo for mask generation")
                return
            }
            guard !Task.isCancelled else { return }

            let guideCG: CGImage? = await Task.detached(priority: .userInitiated) {
                if let uncroppedCI = try? pipeline.renderUncropped(.default, quality: .preview(maxPixelSize: 1600)),
                   let renderedGuide = RenderContext.shared.makeCGImage(uncroppedCI) {
                    return renderedGuide
                }
                return pipeline.source.embeddedPreview(maxPixelSize: 1600)
            }.value

            guard !Task.isCancelled else { return }
            guard let guideCG else {
                self.showToast("Could not prepare guide image for AI masking")
                return
            }

            do {
                let cacheKey = try await MaskGenerator.generateMask(
                    kind: kind,
                    photoID: targetPhotoID,
                    guideImage: guideCG,
                    baseDirectory: workspaceDir
                )
                guard !Task.isCancelled,
                      let currentTarget = self.photos.first(where: { $0.id == targetPhotoID }) else {
                    return
                }
                let layer = MaskLayer(
                    name: layerName,
                    kind: kind,
                    maskCacheKey: cacheKey,
                    isEnabled: true,
                    isInverted: (kind == .background)
                )
                currentTarget.settings.masks.append(layer)
                currentTarget.recordHistory(label: "Add Mask: \(layer.name)", newSettings: currentTarget.settings)
                if self.activePhotoID == targetPhotoID {
                    self.selectedMaskID = layer.id
                    self.scheduleRender(immediatePreview: true)
                    self.refreshDisplayOverlay()
                }
                self.scheduleSidecarSave(for: currentTarget)
                self.scheduleCatalogSave()
                self.objectWillChange.send()
                self.showToast("Created \(layer.name) mask")
            } catch is CancellationError {
                return
            } catch {
                self.showToast(error.localizedDescription)
            }
        }
    }

    func commitMaskDiscreteChange(label: String) {
        guard let photo = activePhoto else { return }
        photo.recordHistory(label: label, newSettings: photo.settings)
        objectWillChange.send()
        scheduleSidecarSave(for: photo)
        scheduleCatalogSave()
        if activeModule == .develop {
            scheduleRender(immediatePreview: true)
            refreshDisplayOverlay()
        }
    }

    func toggleClippingOverlay() {
        guard activeModule == .develop else { return }
        if showShadowClipping || showHighlightClipping {
            showShadowClipping = false
            showHighlightClipping = false
            showToast("Clipping Warnings: Off")
        } else {
            showShadowClipping = true
            showHighlightClipping = true
            showToast("Clipping Warnings: On (Shadows/Highlights)")
        }
    }

    func toggleAutoAdvance() {
        autoAdvanceEnabled.toggle()
        showToast(autoAdvanceEnabled ? "Auto-Advance: On" : "Auto-Advance: Off")
    }

    func refreshDisplayOverlay() {
        overlayTask?.cancel()
        overlayTask = nil

        let rubylithMask = activeRubylithMask
        let showHL = showHighlightClipping
        let showSH = showShadowClipping

        guard (rubylithMask != nil || showHL || showSH),
              activeModule == .develop,
              let base = renderedImage,
              let photo = activePhoto else {
            overlayRenderedImage = nil
            return
        }

        let photoID = photo.id
        let crop = photo.settings.crop
        let gen = renderGeneration
        let workspaceDir = workspaceDirectory

        overlayTask = Task { [weak self] in
            let overlaid = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                var current = base
                if let rubylithMask {
                    if let red = MaskOverlayRenderer.applyRubylith(
                        to: current,
                        mask: rubylithMask,
                        crop: crop,
                        baseDirectory: workspaceDir
                    ) {
                        current = red
                    }
                }
                if showHL || showSH {
                    if let clip = ClippingOverlayRenderer.apply(
                        to: current,
                        showHighlights: showHL,
                        showShadows: showSH
                    ) {
                        current = clip
                    }
                }
                return current
            }.value

            guard let self,
                  !Task.isCancelled,
                  self.activeModule == .develop,
                  self.activePhotoID == photoID,
                  self.renderGeneration == gen else {
                return
            }
            self.overlayRenderedImage = overlaid
        }
    }

    func setRating(_ rating: Int, for item: PhotoItem? = nil, allowAutoAdvance: Bool = false) {
        let clamped = max(0, min(5, rating))
        let targets = item.map { [$0] } ?? targetPhotosForBatchAction
        guard !targets.isEmpty else { return }
        for target in targets {
            target.rating = clamped
            scheduleSidecarSave(for: target)
        }
        objectWillChange.send()
        if allowAutoAdvance,
           item == nil,
           targets.count == 1,
           (autoAdvanceEnabled || NSEvent.modifierFlags.contains(.capsLock)) {
            selectNextPhoto()
        }
    }

    func setFlag(_ flag: PickFlag, for item: PhotoItem? = nil, allowAutoAdvance: Bool = false) {
        let targets = item.map { [$0] } ?? targetPhotosForBatchAction
        guard !targets.isEmpty else { return }
        for target in targets {
            target.flag = flag
            scheduleSidecarSave(for: target)
        }
        objectWillChange.send()
        if allowAutoAdvance,
           item == nil,
           targets.count == 1,
           (autoAdvanceEnabled || NSEvent.modifierFlags.contains(.capsLock)) {
            selectNextPhoto()
        }
    }

    // MARK: - Editing, Undo/Redo, Presets, Copy/Paste

    func updateActiveSettings(_ newSettings: EditSettings) {
        guard let photo = activePhoto else { return }
        var adjusted = newSettings
        if adjusted.crop.aspectRatio != photo.settings.crop.aspectRatio,
           adjusted.crop.aspectRatio != .free,
           adjusted.crop != .none {
            adjusted.crop.rect = Self.snapCropRect(
                adjusted.crop.rect,
                to: adjusted.crop.aspectRatio,
                sourceSize: photo.source?.nativeSize ?? renderedImageSize,
                quarterTurns: adjusted.crop.quarterTurns
            )
        }
        guard photo.settings != adjusted else { return }
        photo.settings = adjusted
        if activeModule == .develop {
            scheduleRender(immediatePreview: false)
        }
        scheduleSidecarSave(for: photo)
    }

    private static func snapCropRect(
        _ rect: CGRect,
        to aspectRatio: AspectRatio,
        sourceSize: CGSize,
        quarterTurns: Int
    ) -> CGRect {
        let orientedSize: CGSize = (quarterTurns % 2 == 1)
            ? CGSize(width: sourceSize.height, height: sourceSize.width)
            : sourceSize
        guard orientedSize.width > 0, orientedSize.height > 0 else { return rect }

        let targetVisual: CGFloat = switch aspectRatio {
        case .free:
            orientedSize.width / orientedSize.height
        case .original:
            orientedSize.width / orientedSize.height
        case .square:
            1.0
        case .r4x5:
            orientedSize.width >= orientedSize.height ? 5.0 / 4.0 : 4.0 / 5.0
        case .r3x2:
            orientedSize.width >= orientedSize.height ? 3.0 / 2.0 : 2.0 / 3.0
        case .r16x9:
            orientedSize.width >= orientedSize.height ? 16.0 / 9.0 : 9.0 / 16.0
        }

        let normRatio = targetVisual / (orientedSize.width / orientedSize.height)
        let currentW = max(0.05, rect.width)
        let currentH = max(0.05, rect.height)

        var newW = currentW
        var newH = newW / normRatio
        if newH > currentH {
            newH = currentH
            newW = newH * normRatio
        }
        newW = min(1.0, max(0.05, newW))
        newH = min(1.0, max(0.05, newH))

        let cx = rect.midX
        let cy = rect.midY
        let x = max(0, min(1 - newW, cx - newW / 2))
        let y = max(0, min(1 - newH, cy - newH / 2))
        return CGRect(x: x, y: y, width: newW, height: newH)
    }

    func onEditingChanged(_ editing: Bool) {
        guard let photo = activePhoto else { return }
        if editing {
            isDraggingSlider = true
            cancelPrefetch()
            viewportTile = nil
            if dragBaselineSettings == nil {
                dragBaselineSettings = photo.settings
            }
            refreshDisplayOverlay()
        } else {
            isDraggingSlider = false
            let baseline = dragBaselineSettings ?? photo.history[photo.historyIndex].settings
            dragBaselineSettings = nil
            if photo.settings != baseline {
                let label = EditSettings.describeChange(from: baseline, to: photo.settings)
                photo.recordHistory(label: label, newSettings: photo.settings)
                scheduleSidecarSave(for: photo)
                objectWillChange.send()
            }
            refreshDisplayOverlay()
            if activeModule == .develop {
                scheduleRender(immediatePreview: true)
            }
        }
    }

    func undo() {
        guard let photo = activePhoto else { return }
        if photo.undo() {
            if let sid = selectedMaskID, !photo.settings.masks.contains(where: { $0.id == sid }) {
                selectedMaskID = photo.settings.masks.first?.id
            } else if selectedMaskID == nil {
                selectedMaskID = photo.settings.masks.first?.id
            }
            objectWillChange.send()
            scheduleRender(immediatePreview: true)
            refreshDisplayOverlay()
            scheduleSidecarSave(for: photo)
            showToast("Undo: \(photo.history[photo.historyIndex].label)")
        }
    }

    func redo() {
        guard let photo = activePhoto else { return }
        if photo.redo() {
            if let sid = selectedMaskID, !photo.settings.masks.contains(where: { $0.id == sid }) {
                selectedMaskID = photo.settings.masks.first?.id
            } else if selectedMaskID == nil {
                selectedMaskID = photo.settings.masks.first?.id
            }
            objectWillChange.send()
            scheduleRender(immediatePreview: true)
            refreshDisplayOverlay()
            scheduleSidecarSave(for: photo)
            showToast("Redo: \(photo.history[photo.historyIndex].label)")
        }
    }

    func jumpToHistory(index: Int) {
        guard let photo = activePhoto else { return }
        if photo.jumpToHistory(index: index) {
            if let sid = selectedMaskID, !photo.settings.masks.contains(where: { $0.id == sid }) {
                selectedMaskID = photo.settings.masks.first?.id
            } else if selectedMaskID == nil {
                selectedMaskID = photo.settings.masks.first?.id
            }
            objectWillChange.send()
            scheduleRender(immediatePreview: true)
            refreshDisplayOverlay()
            scheduleSidecarSave(for: photo)
        }
    }

    func applyPreset(_ preset: Preset) {
        guard let photo = activePhoto else { return }
        let updated = PresetLibrary.apply(preset, to: photo.settings)
        guard updated != photo.settings else { return }
        photo.settings = updated
        photo.recordHistory(label: "Apply Preset: \(preset.name)", newSettings: updated)
        objectWillChange.send()
        scheduleRender(immediatePreview: true)
        scheduleSidecarSave(for: photo)
        showToast("Applied preset: \(preset.name)")
    }

    func copySettings() {
        guard let photo = activePhoto else { return }
        copiedSettings = photo.settings
        showToast("Copied edit settings")
    }

    func pasteSettings() {
        guard let copied = copiedSettings else {
            showToast("No copied settings")
            return
        }
        let targets = targetPhotosForBatchAction
        guard !targets.isEmpty else { return }
        var changed = false
        for target in targets {
            if target.settings != copied {
                target.settings = copied
                target.recordHistory(label: "Paste Settings", newSettings: copied)
                scheduleSidecarSave(for: target)
                changed = true
            }
        }
        if changed {
            objectWillChange.send()
        }
        if activeModule == .develop {
            scheduleRender(immediatePreview: true)
        }
        showToast("Pasted settings to \(targets.count) photo\(targets.count == 1 ? "" : "s")")
    }

    func resetAllSettings() {
        let targets = targetPhotosForBatchAction
        guard !targets.isEmpty else { return }
        var changedCount = 0
        for target in targets {
            if !target.settings.isDefault {
                target.settings = .default
                target.recordHistory(label: "Reset All", newSettings: .default)
                scheduleSidecarSave(for: target)
                changedCount += 1
            }
        }
        if changedCount > 0 {
            objectWillChange.send()
        }
        if activeModule == .develop {
            scheduleRender(immediatePreview: true)
        }
        if changedCount > 0 {
            showToast("Reset settings")
        }
    }

    func rotateClockwise() {
        rotate(quarterTurnsDelta: 1, label: "Rotate 90° CW")
    }

    func rotateCounterClockwise() {
        rotate(quarterTurnsDelta: 3, label: "Rotate 90° CCW")
    }

    private func rotate(quarterTurnsDelta: Int, label: String) {
        let targets = targetPhotosForBatchAction
        guard !targets.isEmpty else { return }
        for target in targets {
            var updated = target.settings
            updated.crop.quarterTurns = ((updated.crop.quarterTurns + quarterTurnsDelta) % 4 + 4) % 4
            target.settings = updated
            target.recordHistory(label: label, newSettings: updated)
            scheduleSidecarSave(for: target)
        }
        objectWillChange.send()
        if activeModule == .develop {
            scheduleRender(immediatePreview: true)
        }
        showToast(label)
    }

    // MARK: - Delete (Remove from Library / Move to Trash)

    func requestDeleteSelectedPhotos() {
        let targets = targetPhotosForBatchAction
        guard !targets.isEmpty else { return }
        requestDeletePhotos(targets)
    }

    func requestDeleteRejectedPhotos() {
        let rejected = rejectedPhotos
        guard !rejected.isEmpty else {
            showToast("No rejected photos")
            return
        }
        let title = rejected.count == 1
            ? "Delete 1 Rejected Photo?"
            : "Delete \(rejected.count) Rejected Photos?"
        presentDeleteConfirmation(for: rejected, title: title)
    }

    func requestDeletePhotos(_ targets: [PhotoItem]) {
        guard !targets.isEmpty else { return }
        let title = targets.count == 1
            ? "Delete \"\(targets[0].filename)\"?"
            : "Delete \(targets.count) Photos?"
        presentDeleteConfirmation(for: targets, title: title)
    }

    private func presentDeleteConfirmation(for targets: [PhotoItem], title: String) {
        pendingDeletePhotos = targets
        pendingDeleteTitle = title
        isDeleteConfirmationPresented = true
    }

    func cancelPendingDelete() {
        pendingDeletePhotos = []
        pendingDeleteTitle = ""
        isDeleteConfirmationPresented = false
    }

    func removePhotosFromLibrary(_ targets: [PhotoItem]) {
        guard !targets.isEmpty else {
            cancelPendingDelete()
            return
        }
        let dir = workspaceDirectory
        for target in targets {
            sidecarSaveTasks[target.id]?.cancel()
            sidecarSaveTasks.removeValue(forKey: target.id)
            if let dir {
                CatalogStore.deleteThumbnail(for: target.id, in: dir)
                PreviewPyramidStore.deletePreviews(for: target.id, in: dir)
                MaskStore.deleteMasks(for: target.id, in: dir)
            }
            removeFromLRUCaches(photoID: target.id)
        }
        finalizeRemoval(of: targets)
        cancelPendingDelete()
        showToast("Removed \(targets.count) photo\(targets.count == 1 ? "" : "s") from library")
    }

    func movePhotosToTrash(_ targets: [PhotoItem]) {
        guard !targets.isEmpty else {
            cancelPendingDelete()
            return
        }

        let fm = FileManager.default
        let dir = workspaceDirectory
        var trashed: [PhotoItem] = []
        var firstError: String?

        for target in targets {
            sidecarSaveTasks[target.id]?.cancel()
            sidecarSaveTasks.removeValue(forKey: target.id)

            do {
                if fm.fileExists(atPath: target.url.path) {
                    try fm.trashItem(at: target.url, resultingItemURL: nil)
                }
                trashed.append(target)

                let sidecarURL = SidecarStore.sidecarURL(for: target.url)
                if fm.fileExists(atPath: sidecarURL.path) {
                    try? fm.trashItem(at: sidecarURL, resultingItemURL: nil)
                }
                if let dir {
                    CatalogStore.deleteThumbnail(for: target.id, in: dir)
                    PreviewPyramidStore.deletePreviews(for: target.id, in: dir)
                    MaskStore.deleteMasks(for: target.id, in: dir)
                }
                removeFromLRUCaches(photoID: target.id)
            } catch {
                if firstError == nil {
                    firstError = "\(target.filename): \(error.localizedDescription)"
                }
            }
        }

        if !trashed.isEmpty {
            finalizeRemoval(of: trashed)
        }
        cancelPendingDelete()

        if let firstError {
            if trashed.isEmpty {
                showToast("Could not move to Trash: \(firstError)")
            } else {
                showToast("Moved \(trashed.count) to Trash; failed: \(firstError)")
            }
        } else {
            showToast("Moved \(trashed.count) photo\(trashed.count == 1 ? "" : "s") to Trash")
        }
    }

    private func finalizeRemoval(of targets: [PhotoItem]) {
        let targetIDs = Set(targets.map(\.id))
        let currentList = filteredPhotos

        var nextActiveID: UUID? = activePhotoID
        let activeWasRemoved = activePhotoID.map { targetIDs.contains($0) } ?? false

        if activeWasRemoved {
            if let oldID = activePhotoID,
               let oldIdx = currentList.firstIndex(where: { $0.id == oldID }) {
                let after = currentList[(oldIdx + 1)...].first(where: { !targetIDs.contains($0.id) })
                let before = currentList[..<oldIdx].last(where: { !targetIDs.contains($0.id) })
                nextActiveID = after?.id ?? before?.id
            } else {
                nextActiveID = currentList.first(where: { !targetIDs.contains($0.id) })?.id
            }
            if nextActiveID == nil && activeModule == .develop {
                nextActiveID = photos.first(where: { !targetIDs.contains($0.id) })?.id
            }
        }

        photos.removeAll { targetIDs.contains($0.id) }
        selectedPhotoIDs.subtract(targetIDs)

        if activeWasRemoved {
            dragBaselineSettings = nil
            isDraggingSlider = false
            cancelRenders()
            activePhotoID = nextActiveID
            if let nextActiveID, selectedPhotoIDs.isEmpty {
                selectedPhotoIDs = [nextActiveID]
            }
            if activePhotoID == nil {
                fullQualityRenderedKey = nil
                viewportTile = nil
                renderedImage = nil
                renderedImageSize = .zero
                histogram = nil
                isCropToolActive = false
                resetZoom()
                showBeforeAfter = false
            } else if activeModule == .develop {
                fullQualityRenderedKey = nil
                viewportTile = nil
                histogram = nil
                if let nextPhoto = activePhoto {
                    presentImmediateCachedPreviewIfAvailable(for: nextPhoto)
                } else {
                    renderedImage = nil
                    renderedImageSize = .zero
                }
                scheduleRender(immediatePreview: true)
            }
        } else if activePhotoID == nil, let first = filteredPhotos.first ?? photos.first {
            activePhotoID = first.id
            if selectedPhotoIDs.isEmpty {
                selectedPhotoIDs = [first.id]
            }
        }
        scheduleCatalogSave()
    }

    // MARK: - Catalog & Sidecar Autosave

    private func makeCatalogSnapshot() -> CatalogDocument {
        CatalogDocument(
            version: 1,
            updatedAt: Date(),
            filterState: CatalogFilterState(
                flagFilter: flagFilter.rawValue,
                minimumRating: minimumRating,
                thumbnailSize: thumbnailSize
            ),
            activePhotoID: activePhotoID,
            photos: photos.map { $0.toCatalogRecord() }
        )
    }

    private func scheduleCatalogSave() {
        guard !isRestoringCatalog, hasValidWorkspaceDirectory, let dir = workspaceDirectory else { return }
        catalogSaveTask?.cancel()
        catalogSaveTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(350))
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            let snapshot = self.makeCatalogSnapshot()
            await Task.detached(priority: .utility) {
                try? CatalogStore.save(snapshot, to: dir)
            }.value
        }
    }

    private func scheduleSidecarSave(for item: PhotoItem) {
        scheduleCatalogSave()
        guard hasValidWorkspaceDirectory, SidecarStore.storageDirectory != nil else { return }
        let itemID = item.id
        let url = item.url
        sidecarSaveTasks[itemID]?.cancel()
        sidecarSaveTasks[itemID] = Task { [weak self, weak item] in
            do {
                try await Task.sleep(for: .milliseconds(500))
            } catch {
                return
            }
            guard let item, !Task.isCancelled else { return }
            let doc = item.sidecarDocument
            await Task.detached(priority: .utility) {
                try? SidecarStore.save(doc, for: url)
            }.value
            self?.sidecarSaveTasks.removeValue(forKey: itemID)
        }
    }

    // MARK: - Async Rendering Pipeline & Caches

    func cancelPrefetch() {
        prefetchTask?.cancel()
        prefetchTask = nil
    }

    func cancelRenders() {
        renderGeneration &+= 1
        pendingRenderRequest = nil
        previewLoopID = nil
        previewLoopTask?.cancel()
        previewLoopTask = nil
        isPreviewRenderInFlight = false
        fullRenderTask?.cancel()
        fullRenderTask = nil
        panRefineTask?.cancel()
        panRefineTask = nil
        overlayTask?.cancel()
        overlayTask = nil
        cancelPrefetch()
        isRendering = false
    }

    private func clearAllLRUCaches() {
        _ = standardPreviewLRU.removeAll()
        _ = fullPreviewLRU.removeAll()
        for (_, item) in halfDecodeLRU.removeAll() {
            item.pipeline?.evictAllDecodedCaches()
            item.source?.evictAllDecodedCaches()
        }
        for (_, item) in fullDecodeLRU.removeAll() {
            item.pipeline?.evictFullResolutionCache()
            item.source?.evictFullResolutionCache()
        }
    }

    private func removeFromLRUCaches(photoID: UUID) {
        _ = standardPreviewLRU.removeAll { $0.photoID == photoID }
        _ = fullPreviewLRU.removeAll { $0.photoID == photoID }
        if let half = halfDecodeLRU.remove(photoID) {
            half.pipeline?.evictAllDecodedCaches()
            half.source?.evictAllDecodedCaches()
        }
        if let full = fullDecodeLRU.remove(photoID) {
            full.pipeline?.evictFullResolutionCache()
            full.source?.evictFullResolutionCache()
        }
    }

    private func touchHalfDecodeLRU(_ photo: PhotoItem) {
        let evicted = halfDecodeLRU.set(photo.id, value: photo)
        for (_, oldItem) in evicted where oldItem.id != photo.id {
            oldItem.pipeline?.evictAllDecodedCaches()
            oldItem.source?.evictAllDecodedCaches()
        }
    }

    private func touchFullDecodeLRU(_ photo: PhotoItem) {
        touchHalfDecodeLRU(photo)
        let evicted = fullDecodeLRU.set(photo.id, value: photo)
        for (_, oldItem) in evicted where oldItem.id != photo.id {
            oldItem.pipeline?.evictFullResolutionCache()
            oldItem.source?.evictFullResolutionCache()
        }
    }

    private func effectiveNativeSize(for photo: PhotoItem?) -> CGSize? {
        guard let photo else { return nil }
        if let native = photo.source?.nativeSize, native.width > 0, native.height > 0 {
            return native
        }
        if let meta = photo.metadata, meta.pixelWidth > 0, meta.pixelHeight > 0 {
            return CGSize(width: meta.pixelWidth, height: meta.pixelHeight)
        }
        return nil
    }

    private nonisolated static func fittedDisplaySize(
        imageSize: CGSize,
        canvasSize: CGSize,
        padding: CGFloat
    ) -> CGSize {
        let availW = max(1, canvasSize.width - padding * 2)
        let availH = max(1, canvasSize.height - padding * 2)
        guard imageSize.width > 0, imageSize.height > 0 else {
            return CGSize(width: availW, height: availH)
        }
        let scale = min(availW / imageSize.width, availH / imageSize.height)
        return CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
    }

    private func presentImmediateCachedPreviewIfAvailable(for photo: PhotoItem) {
        let effectiveSettings = showBeforeAfter ? EditSettings.default : photo.settings
        let fingerprint = PreviewPyramidStore.settingsFingerprint(
            effectiveSettings,
            showBeforeAfter: showBeforeAfter
        )
        let key = PreviewCacheKey(photoID: photo.id, fingerprint: fingerprint)

        if !isCropToolActive, let cachedFull = fullPreviewLRU.get(key) {
            renderedImage = cachedFull
            renderedImageSize = CGSize(width: cachedFull.width, height: cachedFull.height)
            fullQualityRenderedKey = FullQualityKey(
                photoID: photo.id,
                settings: effectiveSettings,
                showBeforeAfter: showBeforeAfter
            )
            return
        }

        if !isCropToolActive, let cachedStd = standardPreviewLRU.get(key) {
            renderedImage = cachedStd
            renderedImageSize = CGSize(width: cachedStd.width, height: cachedStd.height)
            return
        }

        // Level 0 instant fallback so photo switches never flash a blank screen
        if let thumb = photo.thumbnail {
            renderedImage = thumb
            renderedImageSize = CGSize(width: thumb.width, height: thumb.height)
        } else {
            renderedImage = nil
            renderedImageSize = .zero
        }
    }

    private func fittedLongEdge(for photo: PhotoItem, settings: EditSettings) -> Int {
        if let native = effectiveNativeSize(for: photo) {
            let turns = ((settings.crop.quarterTurns % 4) + 4) % 4
            let oriented = (turns % 2 == 1)
                ? CGSize(width: native.height, height: native.width)
                : native
            let fitScale = min(
                max(1, canvasPixelSize.width) / oriented.width,
                max(1, canvasPixelSize.height) / oriented.height
            )
            let fittedLong = Int((max(oriented.width, oriented.height) * fitScale).rounded())
            return max(640, min(2400, fittedLong))
        }
        let maxDim = Int(max(canvasPixelSize.width, canvasPixelSize.height))
        return max(640, min(2400, maxDim))
    }

    func scheduleRender(immediatePreview: Bool) {
        guard activeModule == .develop, let photo = activePhoto else { return }

        cancelPrefetch()
        fullRenderTask?.cancel()
        fullRenderTask = nil
        panRefineTask?.cancel()
        panRefineTask = nil
        renderGeneration &+= 1
        let generation = renderGeneration

        let effectiveSettings = showBeforeAfter ? EditSettings.default : photo.settings
        let uncropped = isCropToolActive && !showBeforeAfter
        let fitted = fittedLongEdge(for: photo, settings: effectiveSettings)
        let isDrag = isDraggingSlider && !immediatePreview
        let maxPixelSize = isDrag ? min(fitted, 1024) : fitted

        pendingRenderRequest = PendingRenderRequest(
            photo: photo,
            settings: effectiveSettings,
            uncropped: uncropped,
            maxPixelSize: maxPixelSize,
            isInteractiveDrag: isDrag,
            generation: generation
        )

        if !isPreviewRenderInFlight {
            startPreviewLoop()
        }
    }

    private func startPreviewLoop() {
        let loopID = UUID()
        previewLoopID = loopID
        isPreviewRenderInFlight = true
        previewLoopTask?.cancel()

        previewLoopTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.previewLoopID == loopID {
                    self.isPreviewRenderInFlight = false
                    self.previewLoopTask = nil
                    self.previewLoopID = nil
                }
            }

            while !Task.isCancelled, self.previewLoopID == loopID {
                guard let request = self.pendingRenderRequest else { break }
                self.pendingRenderRequest = nil

                guard self.activeModule == .develop,
                      self.activePhotoID == request.photo.id else {
                    continue
                }

                let effectiveSettings = request.settings
                let uncropped = request.uncropped
                let maxPixelSize = request.maxPixelSize
                let fingerprint = PreviewPyramidStore.settingsFingerprint(
                    effectiveSettings,
                    showBeforeAfter: self.showBeforeAfter
                )
                let cacheKey = PreviewCacheKey(photoID: request.photo.id, fingerprint: fingerprint)
                let workspaceDir = self.workspaceDirectory
                let shouldSaveDiskPreview = !request.isInteractiveDrag && !uncropped

                // Fast Path 1: Memory LRU hit (skip RAW decode completely)
                if !uncropped {
                    if let cachedFull = self.fullPreviewLRU.get(cacheKey) {
                        self.fullQualityRenderedKey = FullQualityKey(
                            photoID: request.photo.id,
                            settings: effectiveSettings,
                            showBeforeAfter: self.showBeforeAfter
                        )
                        self.viewportTile = nil
                        self.renderedImage = cachedFull
                        self.renderedImageSize = CGSize(width: cachedFull.width, height: cachedFull.height)
                        self.isRendering = false
                        self.computeHistogramIfNeeded(from: cachedFull, photoID: request.photo.id, generation: request.generation)
                        if request.photo.source == nil {
                            Task { [weak self] in _ = await self?.ensureSourceLoaded(for: request.photo) }
                        }
                        if self.pendingRenderRequest == nil {
                            self.scheduleLookaheadPrefetch(around: request.photo.id)
                        }
                        continue
                    }

                    if !request.isInteractiveDrag, let cachedStd = self.standardPreviewLRU.get(cacheKey) {
                        self.fullQualityRenderedKey = nil
                        self.viewportTile = nil
                        self.renderedImage = cachedStd
                        self.renderedImageSize = CGSize(width: cachedStd.width, height: cachedStd.height)
                        self.isRendering = false
                        self.computeHistogramIfNeeded(from: cachedStd, photoID: request.photo.id, generation: request.generation)
                        if request.photo.source == nil {
                            Task { [weak self] in _ = await self?.ensureSourceLoaded(for: request.photo) }
                        }
                        self.finishPreviewStep(request: request)
                        continue
                    }
                }

                // Fast Path 2: Disk Level 1 Standard preview hit
                if !request.isInteractiveDrag, !uncropped, let workspaceDir {
                    let photoID = request.photo.id
                    let diskCG = await Task.detached(priority: .userInitiated) {
                        PreviewPyramidStore.loadPreview(
                            for: photoID,
                            level: .standard,
                            fingerprint: fingerprint,
                            in: workspaceDir
                        )
                    }.value

                    guard !Task.isCancelled,
                          self.previewLoopID == loopID,
                          self.activeModule == .develop,
                          self.activePhotoID == request.photo.id else {
                        continue
                    }

                    if let diskCG, self.pendingRenderRequest == nil {
                        self.standardPreviewLRU.set(cacheKey, value: diskCG)
                        self.fullQualityRenderedKey = nil
                        self.viewportTile = nil
                        self.renderedImage = diskCG
                        self.renderedImageSize = CGSize(width: diskCG.width, height: diskCG.height)
                        self.isRendering = false
                        self.computeHistogramIfNeeded(from: diskCG, photoID: photoID, generation: request.generation)
                        if request.photo.source == nil {
                            Task { [weak self] in _ = await self?.ensureSourceLoaded(for: request.photo) }
                        }
                        self.finishPreviewStep(request: request)
                        continue
                    }
                }

                if !request.isInteractiveDrag && self.renderedImage == nil {
                    self.isRendering = true
                }

                guard let pipeline = await self.ensureSourceLoaded(for: request.photo) else {
                    if self.previewLoopID == loopID && self.isRendering {
                        self.isRendering = false
                    }
                    continue
                }

                guard !Task.isCancelled,
                      self.previewLoopID == loopID,
                      self.activeModule == .develop,
                      self.activePhotoID == request.photo.id else {
                    if self.previewLoopID == loopID && self.isRendering {
                        self.isRendering = false
                    }
                    continue
                }

                // Level 0 Embedded JPEG quick-first-frame when LibRaw hasn't decoded yet
                let currentEdge = self.renderedImage.map { max($0.width, $0.height) } ?? 0
                if !request.isInteractiveDrag &&
                    currentEdge < 900 &&
                    !pipeline.source.hasCachedHalfLibRaw &&
                    effectiveSettings.crop.isIdentityRect {
                    let embeddedCG = await Task.detached(priority: .userInitiated) {
                        pipeline.source.embeddedPreview(maxPixelSize: 2048)
                    }.value
                    if !Task.isCancelled,
                       self.previewLoopID == loopID,
                       self.activeModule == .develop,
                       self.activePhotoID == request.photo.id,
                       self.pendingRenderRequest == nil,
                       let embeddedCG {
                        self.renderedImage = embeddedCG
                        self.renderedImageSize = CGSize(width: embeddedCG.width, height: embeddedCG.height)
                        self.isRendering = false
                    }
                }

                self.touchHalfDecodeLRU(request.photo)

                let now = CFAbsoluteTimeGetCurrent()
                let shouldComputeHistogram = !request.isInteractiveDrag || (now - self.lastHistogramTime) >= 0.15
                if shouldComputeHistogram {
                    self.lastHistogramTime = now
                }

                let output = await Task.detached(priority: .userInitiated) { () -> (CGImage?, CGSize, Histogram?) in
                    if Task.isCancelled { return (nil, .zero, nil) }
                    do {
                        let quality = RenderQuality.preview(maxPixelSize: maxPixelSize)
                        let ciImage = uncropped
                            ? try pipeline.renderUncropped(effectiveSettings, quality: quality)
                            : try pipeline.render(effectiveSettings, quality: quality)
                        if Task.isCancelled { return (nil, .zero, nil) }
                        let cgImage = RenderContext.shared.makeCGImage(ciImage)
                        let hist: Histogram? = shouldComputeHistogram
                            ? HistogramCalculator.compute(ciImage, context: .shared)
                            : nil
                        let size = ciImage.extent.size
                        return (cgImage, size, hist)
                    } catch {
                        return (nil, .zero, nil)
                    }
                }.value

                guard !Task.isCancelled,
                      self.previewLoopID == loopID,
                      self.activeModule == .develop,
                      self.activePhotoID == request.photo.id else {
                    continue
                }

                if let pending = self.pendingRenderRequest, pending.photo.id != request.photo.id {
                    continue
                }

                if let cg = output.0 {
                    self.fullQualityRenderedKey = nil
                    self.viewportTile = nil
                    self.renderedImage = cg
                    self.renderedImageSize = output.1

                    if shouldSaveDiskPreview {
                        self.standardPreviewLRU.set(cacheKey, value: cg)
                        if let workspaceDir {
                            let photoID = request.photo.id
                            Task.detached(priority: .utility) {
                                try? PreviewPyramidStore.savePreview(
                                    cg,
                                    for: photoID,
                                    level: .standard,
                                    fingerprint: fingerprint,
                                    in: workspaceDir
                                )
                            }
                        }
                    }
                }
                if let hist = output.2 {
                    self.histogram = hist
                }
                if self.isRendering {
                    self.isRendering = false
                }

                self.finishPreviewStep(request: request)
            }
        }
    }

    private func finishPreviewStep(request: PendingRenderRequest) {
        guard pendingRenderRequest == nil,
              !isDraggingSlider,
              !isPinchingZoom else {
            return
        }
        if needsFullQuality && !isCropToolActive {
            scheduleFullQualityRefine(immediate: false, delayMilliseconds: 250, forGeneration: request.generation)
        } else if !isCropToolActive {
            scheduleLookaheadPrefetch(around: request.photo.id)
        }
    }

    private func computeHistogramIfNeeded(from cgImage: CGImage, photoID: UUID, generation: UInt64) {
        guard histogram == nil else { return }
        Task { [weak self] in
            let hist = await Task.detached(priority: .utility) {
                let ci = CIImage(cgImage: cgImage)
                return HistogramCalculator.compute(ci, context: .shared)
            }.value
            guard let self,
                  self.activeModule == .develop,
                  self.activePhotoID == photoID,
                  self.renderGeneration == generation,
                  self.histogram == nil else { return }
            self.histogram = hist
        }
    }

    private func scheduleFullQualityRefine(
        immediate: Bool,
        delayMilliseconds: Int = 250,
        forGeneration existingGeneration: UInt64? = nil
    ) {
        guard activeModule == .develop,
              needsFullQuality,
              !isCropToolActive,
              let photo = activePhoto else { return }

        let effectiveSettings = showBeforeAfter ? EditSettings.default : photo.settings
        let key = FullQualityKey(
            photoID: photo.id,
            settings: effectiveSettings,
            showBeforeAfter: showBeforeAfter
        )
        if fullQualityRenderedKey == key && renderedImage != nil {
            if viewportTile != nil { viewportTile = nil }
            return
        }

        let fingerprint = PreviewPyramidStore.settingsFingerprint(
            effectiveSettings,
            showBeforeAfter: showBeforeAfter
        )
        let cacheKey = PreviewCacheKey(photoID: photo.id, fingerprint: fingerprint)

        // Instant Level 2 hit from memory LRU
        if let cachedFull = fullPreviewLRU.get(cacheKey) {
            fullQualityRenderedKey = key
            viewportTile = nil
            renderedImage = cachedFull
            renderedImageSize = CGSize(width: cachedFull.width, height: cachedFull.height)
            isRendering = false
            computeHistogramIfNeeded(from: cachedFull, photoID: photo.id, generation: existingGeneration ?? renderGeneration)
            scheduleLookaheadPrefetch(around: photo.id)
            return
        }

        fullRenderTask?.cancel()
        cancelPrefetch()

        let generation = existingGeneration ?? renderGeneration
        let targetPhotoID = photo.id
        let needsHistogram = (self.histogram == nil)
        let workspaceDir = self.workspaceDirectory

        fullRenderTask = Task { [weak self] in
            guard let self else { return }
            if !immediate && delayMilliseconds > 0 {
                do {
                    try await Task.sleep(for: .milliseconds(delayMilliseconds))
                } catch {
                    return
                }
            }
            guard !Task.isCancelled,
                  !self.isDraggingSlider,
                  !self.isPinchingZoom,
                  self.needsFullQuality,
                  !self.isCropToolActive,
                  self.activeModule == .develop,
                  self.renderGeneration == generation,
                  self.activePhotoID == targetPhotoID else { return }

            // Check Disk Level 2 cache first (~100 ms vs ~4.6 s LibRaw full decode)
            if let workspaceDir {
                let diskFull = await Task.detached(priority: .userInitiated) {
                    PreviewPyramidStore.loadPreview(
                        for: targetPhotoID,
                        level: .full,
                        fingerprint: fingerprint,
                        in: workspaceDir
                    )
                }.value

                guard !Task.isCancelled,
                      self.renderGeneration == generation,
                      self.activePhotoID == targetPhotoID else { return }

                if let diskFull {
                    self.fullPreviewLRU.set(cacheKey, value: diskFull)
                    self.fullQualityRenderedKey = key
                    self.viewportTile = nil
                    self.renderedImage = diskFull
                    self.renderedImageSize = CGSize(width: diskFull.width, height: diskFull.height)
                    self.isRendering = false
                    self.computeHistogramIfNeeded(from: diskFull, photoID: targetPhotoID, generation: generation)
                    if photo.source == nil {
                        Task { [weak self] in _ = await self?.ensureSourceLoaded(for: photo) }
                    }
                    self.scheduleLookaheadPrefetch(around: targetPhotoID)
                    return
                }
            }

            guard let pipeline = await self.ensureSourceLoaded(for: photo) else { return }
            guard !Task.isCancelled,
                  self.renderGeneration == generation,
                  self.activePhotoID == targetPhotoID else { return }

            self.touchFullDecodeLRU(photo)
            self.isRendering = true

            // Snapshot viewport geometry for Option B tile fast-path
            let snapshotCanvasPts = self.canvasPointSize
            let snapshotZoom = self.zoomState.zoomScale
            let snapshotPan = self.zoomState.panOffset

            // Phase 1: Render 1:1 pipeline + viewport-cropped visible tile first
            let phase1 = await Task.detached(priority: .userInitiated) { () -> (CIImage?, CGImage?, ViewportTileSpec?) in
                if Task.isCancelled { return (nil, nil, nil) }
                do {
                    let ciImage = try pipeline.render(effectiveSettings, quality: .full)
                    if Task.isCancelled { return (nil, nil, nil) }
                    let fitted = Self.fittedDisplaySize(
                        imageSize: ciImage.extent.size,
                        canvasSize: snapshotCanvasPts,
                        padding: 20
                    )
                    if let spec = ViewportCropMath.computeVisibleTile(
                        imageExtent: ciImage.extent,
                        fittedSize: fitted,
                        canvasSize: snapshotCanvasPts,
                        zoomScale: snapshotZoom,
                        panOffset: snapshotPan
                    ), let tileCG = RenderContext.shared.makeCGImage(ciImage, from: spec.pixelRect) {
                        return (ciImage, tileCG, spec)
                    }
                    return (ciImage, nil, nil)
                } catch {
                    return (nil, nil, nil)
                }
            }.value

            guard !Task.isCancelled,
                  self.renderGeneration == generation,
                  self.activePhotoID == targetPhotoID,
                  let fullCI = phase1.0 else {
                if self.activePhotoID == targetPhotoID && self.isRendering {
                    self.isRendering = false
                }
                return
            }

            // Immediately put sharp 1:1 viewport tile on screen before rasterizing full 32 MP CGImage
            if let tileCG = phase1.1, let spec = phase1.2 {
                self.viewportTile = ViewportTile(
                    photoID: targetPhotoID,
                    fingerprint: fingerprint,
                    image: tileCG,
                    normalizedRect: spec.normalizedRect
                )
            }

            // Phase 2: Complete full 1:1 CGImage rasterization & persist disk Level 2
            let phase2 = await Task.detached(priority: .userInitiated) { () -> (CGImage?, CGSize, Histogram?) in
                if Task.isCancelled { return (nil, .zero, nil) }
                let cgImage = RenderContext.shared.makeCGImage(fullCI)
                if Task.isCancelled { return (nil, .zero, nil) }
                let hist: Histogram? = needsHistogram
                    ? HistogramCalculator.compute(fullCI, context: .shared)
                    : nil
                return (cgImage, fullCI.extent.size, hist)
            }.value

            guard !Task.isCancelled,
                  self.renderGeneration == generation,
                  self.activePhotoID == targetPhotoID else {
                if self.activePhotoID == targetPhotoID && self.isRendering {
                    self.isRendering = false
                }
                return
            }

            if let fullCG = phase2.0 {
                self.fullPreviewLRU.set(cacheKey, value: fullCG)
                self.fullQualityRenderedKey = key
                self.viewportTile = nil
                self.renderedImage = fullCG
                self.renderedImageSize = phase2.1

                if let workspaceDir {
                    Task.detached(priority: .utility) {
                        try? PreviewPyramidStore.savePreview(
                            fullCG,
                            for: targetPhotoID,
                            level: .full,
                            fingerprint: fingerprint,
                            in: workspaceDir
                        )
                    }
                }
            }
            if let hist = phase2.2 {
                self.histogram = hist
            }
            self.isRendering = false
            self.scheduleLookaheadPrefetch(around: targetPhotoID)
        }
    }

    // MARK: - Lookahead Prefetch

    private func scheduleLookaheadPrefetch(around centerPhotoID: UUID) {
        guard activeModule == .develop,
              !isDraggingSlider,
              !isPinchingZoom,
              !isCropToolActive,
              !isPreviewRenderInFlight else { return }

        let ordered = filteredPhotos.isEmpty ? photos : filteredPhotos
        guard let centerIdx = ordered.firstIndex(where: { $0.id == centerPhotoID }) else { return }

        let currentItem = ordered[centerIdx]
        var level1Neighbors: [PhotoItem] = []
        if centerIdx + 1 < ordered.count { level1Neighbors.append(ordered[centerIdx + 1]) }
        if centerIdx - 1 >= 0 { level1Neighbors.append(ordered[centerIdx - 1]) }
        if centerIdx + 2 < ordered.count { level1Neighbors.append(ordered[centerIdx + 2]) }

        let nextItem: PhotoItem? = (centerIdx + 1 < ordered.count) ? ordered[centerIdx + 1] : nil
        let showBA = showBeforeAfter

        prefetchTask?.cancel()
        prefetchTask = Task { [weak self] in
            // Short settle delay so rapid arrow-key skimming doesn't spawn useless decodes
            do {
                try await Task.sleep(for: .milliseconds(250))
            } catch {
                return
            }
            guard let self,
                  !Task.isCancelled,
                  self.activeModule == .develop,
                  !self.isDraggingSlider,
                  !self.isPinchingZoom,
                  !self.isCropToolActive,
                  !self.isPreviewRenderInFlight else { return }

            // 1. Standard (Level 1) previews for N+1, N-1
            for neighbor in level1Neighbors.prefix(2) {
                if Task.isCancelled || self.isPreviewRenderInFlight { return }
                await self.prefetchPreview(for: neighbor, level: .standard, showBeforeAfter: showBA)
            }

            // 2. 1:1 (Level 2) prewarm for current photo N so zoom is instantaneous
            if !Task.isCancelled && !self.isPreviewRenderInFlight {
                await self.prefetchPreview(for: currentItem, level: .full, showBeforeAfter: showBA)
            }

            // 3. Standard (Level 1) preview for N+2
            if level1Neighbors.count > 2, !Task.isCancelled, !self.isPreviewRenderInFlight {
                await self.prefetchPreview(for: level1Neighbors[2], level: .standard, showBeforeAfter: showBA)
            }

            // 4. 1:1 (Level 2) prewarm for N+1 if completely idle
            if let nextItem, !Task.isCancelled, !self.isPreviewRenderInFlight {
                await self.prefetchPreview(for: nextItem, level: .full, showBeforeAfter: showBA)
            }
        }
    }

    private func prefetchPreview(for item: PhotoItem, level: PreviewLevel, showBeforeAfter: Bool) async {
        guard !item.isMissing,
              activeModule == .develop,
              !isDraggingSlider,
              !isPinchingZoom,
              !Task.isCancelled else { return }

        let settings = showBeforeAfter ? EditSettings.default : item.settings
        let fingerprint = PreviewPyramidStore.settingsFingerprint(settings, showBeforeAfter: showBeforeAfter)
        let cacheKey = PreviewCacheKey(photoID: item.id, fingerprint: fingerprint)
        let workspaceDir = self.workspaceDirectory
        let itemID = item.id

        switch level {
        case .standard:
            if standardPreviewLRU.contains(cacheKey) || fullPreviewLRU.contains(cacheKey) {
                return
            }
        case .full:
            if fullPreviewLRU.contains(cacheKey) {
                return
            }
        }

        // Check disk cache first without triggering LibRaw decode
        if let workspaceDir {
            let diskCG = await Task.detached(priority: .utility) {
                PreviewPyramidStore.loadPreview(
                    for: itemID,
                    level: level,
                    fingerprint: fingerprint,
                    in: workspaceDir
                )
            }.value

            guard !Task.isCancelled, activeModule == .develop else { return }

            if let diskCG {
                switch level {
                case .standard:
                    standardPreviewLRU.set(cacheKey, value: diskCG)
                case .full:
                    fullPreviewLRU.set(cacheKey, value: diskCG)
                }
                return
            }
        }

        guard let pipeline = await ensureSourceLoaded(for: item),
              !Task.isCancelled,
              activeModule == .develop,
              !isDraggingSlider,
              !isPinchingZoom else { return }

        switch level {
        case .standard:
            touchHalfDecodeLRU(item)
        case .full:
            touchFullDecodeLRU(item)
        }

        let priority: TaskPriority = (level == .standard) ? .utility : .background
        let renderedCG: CGImage? = await Task.detached(priority: priority) { () -> CGImage? in
            if Task.isCancelled { return nil }
            let quality: RenderQuality = (level == .standard)
                ? .preview(maxPixelSize: 2048)
                : .full
            guard let ci = try? pipeline.render(settings, quality: quality), !Task.isCancelled else {
                return nil
            }
            return RenderContext.shared.makeCGImage(ci)
        }.value

        guard !Task.isCancelled, activeModule == .develop, let renderedCG else { return }

        switch level {
        case .standard:
            standardPreviewLRU.set(cacheKey, value: renderedCG)
        case .full:
            fullPreviewLRU.set(cacheKey, value: renderedCG)
        }

        if let workspaceDir {
            Task.detached(priority: .background) {
                try? PreviewPyramidStore.savePreview(
                    renderedCG,
                    for: itemID,
                    level: level,
                    fingerprint: fingerprint,
                    in: workspaceDir
                )
            }
        }
    }

    // MARK: - Helpers

    func showToast(_ message: String) {
        statusClearTask?.cancel()
        statusMessage = message
        statusClearTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(2.5))
            } catch {
                return
            }
            self?.statusMessage = nil
        }
    }
}
