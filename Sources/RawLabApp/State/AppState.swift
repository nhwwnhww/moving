import AppKit
import Combine
import CoreImage
import EditEngine
import Foundation
import RawCore
import UniformTypeIdentifiers
import VideoEngine

@MainActor
final class ZoomController: ObservableObject {
    @Published var zoomScale: CGFloat = 1.0
    @Published var isPinchingZoom: Bool = false
    @Published var isZoomedTo100: Bool = false
    @Published var panOffset: CGSize = .zero
    var dragStartPan: CGSize = .zero
}

@MainActor
final class CanvasFrameBus {
    struct State {
        var ciImage: CIImage?
        var rubylithMask: MaskLayer?
        var cropSettings: CropSettings = .none
        var maskBaseDirectory: URL?
        var showHighlightClipping: Bool = false
        var showShadowClipping: Bool = false
        var isCropToolActive: Bool = false
        var isFullscreenPreview: Bool = false
        var revision: UInt64 = 0
    }

    private(set) var state = State()
    let subject = PassthroughSubject<State, Never>()

    func update(_ mutate: (inout State) -> Void) {
        mutate(&state)
        state.revision &+= 1
        subject.send(state)
    }
}

@MainActor
final class AppState: ObservableObject {
    @Published var mediaMode: MediaMode = .photo
    let videoWorkspace = VideoWorkspaceState()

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
                refreshDisplayOverlay()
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
    @Published var isFullscreenPreview: Bool = false {
        didSet {
            if oldValue != isFullscreenPreview {
                refreshDisplayOverlay()
            }
        }
    }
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
    @Published var pendingDeleteVideos: [VideoItem] = []
    @Published var pendingDeleteTitle: String = ""
    @Published var isDeleteConfirmationPresented: Bool = false
    @Published var isImporting: Bool = false
    @Published var statusMessage: String?

    private var workspaceSecurityScopedURL: URL?
    private var pendingImportURLs: [URL]?
    private var pendingOpenImportPanel: Bool = false

    // Zero-copy GPU Develop canvas bus (bypasses SwiftUI AppState invalidation on slider ticks)
    let canvasFrameBus = CanvasFrameBus()

    @Published var hasRenderedCanvas: Bool = false
    @Published var renderedImageSize: CGSize = .zero
    @Published var navigatorPreviewImage: CGImage?
    @Published var isRendering: Bool = false
    @Published var histogram: Histogram?

    private var currentCanvasCIImage: CIImage?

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
    private var histogramTask: Task<Void, Never>?
    private var navigatorPreviewTask: Task<Void, Never>?
    private var maskGenerationTask: Task<Void, Never>?
    private var fullQualityRenderedKey: FullQualityKey?
    private var renderGeneration: UInt64 = 0
    private var lastHistogramTime: CFAbsoluteTime = 0
    private var sidecarSaveTasks: [UUID: Task<Void, Never>] = [:]
    private var catalogSaveTask: Task<Void, Never>?
    private var isRestoringCatalog: Bool = false
    private var statusClearTask: Task<Void, Never>?
    private var loadingQueueTask: Task<Void, Never>?
    private var videoWorkspaceChangeCancellable: AnyCancellable?

    init() {
        configureVideoWorkspaceCallbacks()

        var resolvedDir: URL?
        var resolvedFromLegacyKey = false
        if let resolved = Self.resolveSavedWorkspaceLocation(from: .standard) {
            self.workspaceSecurityScopedURL = resolved.securityScopedURL
            resolvedDir = resolved.url
            resolvedFromLegacyKey = resolved.fromLegacyKey
        }

        if let url = resolvedDir {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                let standardized = url.standardizedFileURL
                self.workspaceDirectory = standardized
                SidecarStore.storageDirectory = standardized
                if resolvedFromLegacyKey {
                    Self.persistWorkspaceDefaults(for: standardized)
                }
                reloadLensProfiles(from: standardized)
                loadCatalog(from: standardized)
                return
            }
        }

        Self.clearSavedWorkspaceDefaults(from: .standard)
        SidecarStore.storageDirectory = nil
        reloadLensProfiles(from: nil)
    }

    private func configureVideoWorkspaceCallbacks() {
        videoWorkspaceChangeCancellable = videoWorkspace.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
        videoWorkspace.workspaceDirectoryProvider = { [weak self] in
            self?.workspaceDirectory
        }
        videoWorkspace.onCatalogDirty = { [weak self] in
            self?.scheduleCatalogSave()
        }
        videoWorkspace.onOpenDevelop = { [weak self] in
            self?.setModule(.develop)
        }
        videoWorkspace.onRequestImport = { [weak self] in
            self?.importViaPanel()
        }
        videoWorkspace.onRequestDeleteConfirmation = { [weak self] targets, title in
            self?.presentVideoDeleteConfirmation(for: targets, title: title)
        }
        videoWorkspace.onStatusToast = { [weak self] message in
            self?.showToast(message)
        }
    }

    private static func resolveSavedWorkspaceLocation(
        from defaults: UserDefaults
    ) -> (url: URL, securityScopedURL: URL?, fromLegacyKey: Bool)? {
        let bookmarkKeys = [
            (BrandIdentity.workspaceBookmarkDefaultsKey, false),
            (BrandIdentity.legacyWorkspaceBookmarkDefaultsKey, true),
        ]
        for (key, isLegacy) in bookmarkKeys {
            if let bookmark = defaults.data(forKey: key),
               let resolved = CatalogStore.resolveBookmark(bookmark) {
                var scopedURL: URL?
                if resolved.isSecurityScoped && resolved.url.startAccessingSecurityScopedResource() {
                    scopedURL = resolved.url
                }
                return (resolved.url, scopedURL, isLegacy)
            }
        }
        let pathKeys = [
            (BrandIdentity.workspacePathDefaultsKey, false),
            (BrandIdentity.legacyWorkspacePathDefaultsKey, true),
        ]
        for (key, isLegacy) in pathKeys {
            if let savedPath = defaults.string(forKey: key) {
                return (URL(fileURLWithPath: savedPath, isDirectory: true), nil, isLegacy)
            }
        }
        return nil
    }

    private static func persistWorkspaceDefaults(for url: URL, in defaults: UserDefaults = .standard) {
        defaults.set(url.path, forKey: BrandIdentity.workspacePathDefaultsKey)
        if let bookmark = CatalogStore.createBookmark(for: url) {
            defaults.set(bookmark, forKey: BrandIdentity.workspaceBookmarkDefaultsKey)
        }
    }

    private static func clearSavedWorkspaceDefaults(from defaults: UserDefaults) {
        defaults.removeObject(forKey: BrandIdentity.workspacePathDefaultsKey)
        defaults.removeObject(forKey: BrandIdentity.workspaceBookmarkDefaultsKey)
        defaults.removeObject(forKey: BrandIdentity.legacyWorkspacePathDefaultsKey)
        defaults.removeObject(forKey: BrandIdentity.legacyWorkspaceBookmarkDefaultsKey)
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
        if fullQualityRenderedKey == fullKey && hasRenderedCanvas {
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
        MediaFilterEngine.filter(photos, flagFilter: flagFilter, minimumRating: minimumRating)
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
        MediaFilterEngine.contextTargets(for: photo, in: photos, selectedIDs: selectedPhotoIDs)
    }

    // MARK: - Global Media Mode (Photo | Video)

    func setMediaMode(_ mode: MediaMode) {
        guard mediaMode != mode else { return }
        if isDeleteConfirmationPresented {
            cancelPendingDelete()
        }

        switch mode {
        case .photo:
            videoWorkspace.deactivateFromDevelop()
            videoWorkspace.releasePlaybackResources()
            mediaMode = .photo
            if activeModule == .develop {
                if activePhotoID == nil, let first = filteredPhotos.first ?? photos.first {
                    activePhotoID = first.id
                    selectedPhotoIDs = [first.id]
                }
                if let photo = activePhoto {
                    presentImmediateCachedPreviewIfAvailable(for: photo)
                }
                scheduleRender(immediatePreview: true)
            }
        case .video:
            isCropToolActive = false
            isFullscreenPreview = false
            hoveredMaskID = nil
            showMaskOverlay = false
            cancelRenders()
            mediaMode = .video
            videoWorkspace.ensureEngineInitialized()
            if activeModule == .develop {
                videoWorkspace.activateForDevelop()
            }
        }
        scheduleCatalogSave()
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
        Self.persistWorkspaceDefaults(for: standardized)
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
        publishCanvasCIImage(nil)
        navigatorPreviewImage = nil
        histogram = nil
        isCropToolActive = false
        selectedMaskID = nil
        hoveredMaskID = nil
        showMaskOverlay = false
        isMaskingMode = false

        videoWorkspace.resetForCatalogLoad()

        isRestoringCatalog = true
        defer { isRestoringCatalog = false }

        do {
            if let doc = try CatalogStore.load(from: directory) {
                flagFilter = FlagFilter(rawValue: doc.filterState.flagFilter) ?? .all
                minimumRating = max(0, min(5, doc.filterState.minimumRating))
                thumbnailSize = max(120, min(340, doc.filterState.thumbnailSize))

                var restoredItems: [PhotoItem] = []
                restoredItems.reserveCapacity(doc.photos.count)
                var seenPhotoPaths = Set<String>()

                for var record in doc.photos {
                    let resolved = MediaBookmarkResolver.resolve(
                        originalPath: record.originalPath,
                        bookmarkData: record.bookmarkData
                    )
                    record.bookmarkData = resolved.refreshedBookmark
                    let stdPath = resolved.url.path
                    guard !seenPhotoPaths.contains(stdPath) else { continue }
                    seenPhotoPaths.insert(stdPath)

                    let item = PhotoItem(
                        record: record,
                        resolvedURL: resolved.url,
                        isMissing: resolved.isMissing,
                        securityScopedURL: resolved.securityScopedURL
                    )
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

                var restoredVideos: [VideoItem] = []
                restoredVideos.reserveCapacity(doc.videos.count)
                var seenVideoPaths = Set<String>()

                for var record in doc.videos {
                    let resolved = MediaBookmarkResolver.resolve(
                        originalPath: record.originalPath,
                        bookmarkData: record.bookmarkData
                    )
                    record.bookmarkData = resolved.refreshedBookmark
                    let stdPath = resolved.url.path
                    guard !seenVideoPaths.contains(stdPath) else { continue }
                    seenVideoPaths.insert(stdPath)

                    let video = VideoItem(
                        record: record,
                        resolvedURL: resolved.url,
                        isMissing: resolved.isMissing,
                        securityScopedURL: resolved.securityScopedURL
                    )
                    restoredVideos.append(video)
                }

                mediaMode = doc.mediaMode
                videoWorkspace.restore(
                    videos: restoredVideos,
                    activeVideoID: doc.activeVideoID,
                    timeline: doc.timeline,
                    filterState: doc.filterState,
                    workspaceDir: directory
                )

                if mediaMode == .video {
                    videoWorkspace.ensureEngineInitialized()
                    if activeModule == .develop {
                        videoWorkspace.activateForDevelop()
                    }
                } else if activeModule == .develop && activePhotoID != nil {
                    scheduleRender(immediatePreview: true)
                }

                if !restoredItems.isEmpty {
                    let prioritized: [PhotoItem]
                    if let activeID = activePhotoID,
                       let activeIdx = restoredItems.firstIndex(where: { $0.id == activeID }),
                       activeIdx > 0 {
                        var reordered = restoredItems
                        let activeItem = reordered.remove(at: activeIdx)
                        reordered.insert(activeItem, at: 0)
                        prioritized = reordered
                    } else {
                        prioritized = restoredItems
                    }
                    loadItemsInBackground(prioritized)
                }

                let missingPhotos = restoredItems.filter(\.isMissing).count
                let missingVideos = restoredVideos.filter(\.isMissing).count
                let totalMissing = missingPhotos + missingVideos
                if restoredItems.isEmpty && restoredVideos.isEmpty {
                    showToast("Opened empty catalog: \(directory.lastPathComponent)")
                } else {
                    var parts: [String] = []
                    if !restoredItems.isEmpty {
                        parts.append("\(restoredItems.count) photo\(restoredItems.count == 1 ? "" : "s")")
                    }
                    if !restoredVideos.isEmpty {
                        parts.append("\(restoredVideos.count) clip\(restoredVideos.count == 1 ? "" : "s")")
                    }
                    let summary = parts.joined(separator: ", ")
                    if totalMissing > 0 {
                        showToast("Restored \(summary) (\(totalMissing) missing)")
                    } else {
                        showToast("Restored \(summary) from \(directory.lastPathComponent)")
                    }
                }
            } else {
                photos = []
                activePhotoID = nil
                selectedPhotoIDs = []
                flagFilter = .all
                minimumRating = 0
                thumbnailSize = 180
                mediaMode = .photo
                try? CatalogStore.save(CatalogDocument(), to: directory)
                showToast("Initialized catalog in \(directory.lastPathComponent)")
            }
        } catch {
            photos = []
            activePhotoID = nil
            selectedPhotoIDs = []
            mediaMode = .photo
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
        panel.title = "Select or Create \(BrandIdentity.displayName) Data Folder"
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
        panel.title = "Import Media or Folder"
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
            let discovered: (photos: [(url: URL, bookmark: Data?)], videos: [(url: URL, bookmark: Data?)]) =
                await Task.detached(priority: .userInitiated) {
                    let partitioned = Self.discoverSupportedFiles(from: urls)
                    let photoEntries = partitioned.photos.map { fileURL in
                        let standardized = fileURL.standardizedFileURL
                        return (standardized, CatalogStore.createBookmark(for: standardized))
                    }
                    let videoEntries = partitioned.videos.map { fileURL in
                        let standardized = fileURL.standardizedFileURL
                        return (standardized, CatalogStore.createBookmark(for: standardized))
                    }
                    return (photoEntries, videoEntries)
                }.value

            var existingByPath: [String: PhotoItem] = [:]
            for item in photos {
                existingByPath[item.url.standardizedFileURL.path] = item
            }

            var newlyAddedPhotos: [PhotoItem] = []
            var relinkedPhotos: [PhotoItem] = []
            var skippedPhotoDuplicates = 0
            var seenBatchPhotoPaths = Set<String>()

            for entry in discovered.photos {
                let path = entry.url.path
                guard !seenBatchPhotoPaths.contains(path) else { continue }
                seenBatchPhotoPaths.insert(path)

                if let existing = existingByPath[path] {
                    if existing.isMissing {
                        existing.updateOriginalLocation(
                            url: entry.url,
                            bookmarkData: entry.bookmark ?? existing.bookmarkData,
                            securityScopedURL: nil
                        )
                        relinkedPhotos.append(existing)
                    } else {
                        skippedPhotoDuplicates += 1
                    }
                } else {
                    let item = PhotoItem(url: entry.url, bookmarkData: entry.bookmark)
                    newlyAddedPhotos.append(item)
                    existingByPath[path] = item
                }
            }

            if !newlyAddedPhotos.isEmpty {
                photos.append(contentsOf: newlyAddedPhotos)
                if activePhotoID == nil, let first = newlyAddedPhotos.first {
                    activePhotoID = first.id
                    selectedPhotoIDs = [first.id]
                }
            }

            let itemsToLoad = newlyAddedPhotos + relinkedPhotos
            if !itemsToLoad.isEmpty {
                scheduleCatalogSave()
                loadItemsInBackground(itemsToLoad)
            }

            let videoImportResult = videoWorkspace.importVideoEntries(
                discovered.videos,
                workspaceDir: workspaceDirectory
            )

            let importedAnyPhotos = !newlyAddedPhotos.isEmpty || !relinkedPhotos.isEmpty
            let importedAnyVideos = !videoImportResult.added.isEmpty || !videoImportResult.relinked.isEmpty
            if importedAnyVideos && !importedAnyPhotos && mediaMode == .photo {
                setMediaMode(.video)
            } else if importedAnyPhotos && !importedAnyVideos && mediaMode == .video {
                setMediaMode(.photo)
            }

            let totalSkipped = skippedPhotoDuplicates + videoImportResult.skippedDuplicates
            var summaryParts: [String] = []
            if !newlyAddedPhotos.isEmpty {
                summaryParts.append("\(newlyAddedPhotos.count) photo\(newlyAddedPhotos.count == 1 ? "" : "s")")
            }
            if !videoImportResult.added.isEmpty {
                summaryParts.append("\(videoImportResult.added.count) clip\(videoImportResult.added.count == 1 ? "" : "s")")
            }

            if !summaryParts.isEmpty {
                let dupNote = totalSkipped > 0 ? " (\(totalSkipped) duplicate skipped)" : ""
                showToast("Imported \(summaryParts.joined(separator: ", "))\(dupNote)")
            } else if !relinkedPhotos.isEmpty || !videoImportResult.relinked.isEmpty {
                var relinkParts: [String] = []
                if !relinkedPhotos.isEmpty {
                    relinkParts.append("\(relinkedPhotos.count) photo\(relinkedPhotos.count == 1 ? "" : "s")")
                }
                if !videoImportResult.relinked.isEmpty {
                    relinkParts.append("\(videoImportResult.relinked.count) clip\(videoImportResult.relinked.count == 1 ? "" : "s")")
                }
                showToast("Relinked \(relinkParts.joined(separator: ", "))")
            } else if totalSkipped > 0 {
                showToast("Already in catalog (\(totalSkipped) skipped)")
            } else if discovered.photos.isEmpty && discovered.videos.isEmpty {
                showToast("No supported photo or video files found")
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

    private nonisolated static func discoverSupportedFiles(from inputURLs: [URL]) -> (photos: [URL], videos: [URL]) {
        let fm = FileManager.default
        var photoResults: [URL] = []
        var videoResults: [URL] = []

        func appendIfSupported(_ fileURL: URL) {
            if SupportedFormats.isSupported(fileURL) {
                photoResults.append(fileURL)
            } else if VideoSupportedFormats.isSupportedVideo(fileURL) {
                videoResults.append(fileURL)
            }
        }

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
                        appendIfSupported(fileURL)
                    }
                }
            } else {
                appendIfSupported(url)
            }
        }

        let sortByName: (URL, URL) -> Bool = {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        return (photoResults.sorted(by: sortByName), videoResults.sorted(by: sortByName))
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
        MediaFilterEngine.applySelection(
            item: item,
            in: filteredPhotos,
            selectedIDs: &selectedPhotoIDs,
            activeID: &activePhotoID,
            commandDown: commandDown,
            shiftDown: shiftDown
        )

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

        if mediaMode == .video {
            if module == .develop {
                videoWorkspace.activateForDevelop()
            } else {
                isFullscreenPreview = false
                videoWorkspace.deactivateFromDevelop()
            }
            return
        }

        if module == .develop {
            cancelRenders()
            resetZoom()
            showBeforeAfter = false
            fullQualityRenderedKey = nil
            publishCanvasCIImage(nil)
            navigatorPreviewImage = nil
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
            publishCanvasCIImage(nil)
            navigatorPreviewImage = nil
            resetZoom()
            cancelRenders()
        }
    }

    func selectNextPhoto() {
        if let next = MediaFilterEngine.neighborItem(
            offset: 1,
            in: filteredPhotos,
            all: photos,
            activeID: activePhotoID
        ) {
            selectPhoto(next)
        }
    }

    func selectPreviousPhoto() {
        if let prev = MediaFilterEngine.neighborItem(
            offset: -1,
            in: filteredPhotos,
            all: photos,
            activeID: activePhotoID
        ) {
            selectPhoto(prev)
        }
    }

    var canSelectAllMedia: Bool {
        switch mediaMode {
        case .photo:
            let targets = (activeModule == .develop && filteredPhotos.isEmpty) ? photos : filteredPhotos
            return !targets.isEmpty
        case .video:
            let targets = activeModule == .develop
                ? (videoWorkspace.filteredVideos.isEmpty ? videoWorkspace.videos : videoWorkspace.filteredVideos)
                : videoWorkspace.displayedVideos
            return !targets.isEmpty
        }
    }

    func selectAllPhotos() {
        let targets = (activeModule == .develop && filteredPhotos.isEmpty) ? photos : filteredPhotos
        let previousActiveID = activePhotoID
        MediaFilterEngine.selectAll(
            in: targets,
            selectedIDs: &selectedPhotoIDs,
            activeID: &activePhotoID
        )
        if previousActiveID != activePhotoID {
            onActivePhotoChanged()
        }
    }

    func selectAllMedia() {
        switch mediaMode {
        case .photo:
            selectAllPhotos()
        case .video:
            videoWorkspace.selectAllVideos(inDevelop: activeModule == .develop)
        }
    }

    private func onActivePhotoChanged() {
        dragBaselineSettings = nil
        isDraggingSlider = false
        cancelRenders()
        resetZoom()
        showBeforeAfter = false
        fullQualityRenderedKey = nil
        hoveredMaskID = nil
        showMaskOverlay = false
        selectedMaskID = activePhoto?.settings.masks.first?.id
        if activeModule == .develop {
            histogram = nil
            if let photo = activePhoto {
                presentImmediateCachedPreviewIfAvailable(for: photo)
            } else {
                publishCanvasCIImage(nil)
                navigatorPreviewImage = nil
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
            showToast("Please select a \(BrandIdentity.displayName) Data folder first")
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
        let rubylith = activeRubylithMask
        let crop = activePhoto?.settings.crop ?? .none
        let showHL = showHighlightClipping
        let showSH = showShadowClipping
        let maskDir = workspaceDirectory
        let cropActive = isCropToolActive
        let fullscreen = isFullscreenPreview

        canvasFrameBus.update { state in
            state.rubylithMask = rubylith
            state.cropSettings = crop
            state.maskBaseDirectory = maskDir
            state.showHighlightClipping = showHL
            state.showShadowClipping = showSH
            state.isCropToolActive = cropActive
            state.isFullscreenPreview = fullscreen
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
        pendingDeleteVideos = []
        pendingDeletePhotos = targets
        pendingDeleteTitle = title
        isDeleteConfirmationPresented = true
    }

    private func presentVideoDeleteConfirmation(for targets: [VideoItem], title: String) {
        pendingDeletePhotos = []
        pendingDeleteVideos = targets
        pendingDeleteTitle = title
        isDeleteConfirmationPresented = true
    }

    func cancelPendingDelete() {
        pendingDeletePhotos = []
        pendingDeleteVideos = []
        pendingDeleteTitle = ""
        isDeleteConfirmationPresented = false
    }

    func confirmMovePendingToTrash() {
        if !pendingDeleteVideos.isEmpty {
            let targets = pendingDeleteVideos
            cancelPendingDelete()
            videoWorkspace.moveVideosToTrash(targets)
        } else if !pendingDeletePhotos.isEmpty {
            movePhotosToTrash(pendingDeletePhotos)
        } else {
            cancelPendingDelete()
        }
    }

    func confirmRemovePendingFromLibrary() {
        if !pendingDeleteVideos.isEmpty {
            let targets = pendingDeleteVideos
            cancelPendingDelete()
            videoWorkspace.removeVideosFromLibrary(targets)
        } else if !pendingDeletePhotos.isEmpty {
            removePhotosFromLibrary(pendingDeletePhotos)
        } else {
            cancelPendingDelete()
        }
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
        let activeWasRemoved = activePhotoID.map { targetIDs.contains($0) } ?? false
        let nextActiveID = MediaFilterEngine.nextActiveAfterRemoving(
            targetIDs: targetIDs,
            filtered: filteredPhotos,
            all: photos,
            activeID: activePhotoID,
            preferFallbackInAll: activeModule == .develop
        )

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
                publishCanvasCIImage(nil)
                navigatorPreviewImage = nil
                histogram = nil
                isCropToolActive = false
                resetZoom()
                showBeforeAfter = false
            } else if activeModule == .develop {
                fullQualityRenderedKey = nil
                histogram = nil
                if let nextPhoto = activePhoto {
                    presentImmediateCachedPreviewIfAvailable(for: nextPhoto)
                } else {
                    publishCanvasCIImage(nil)
                    navigatorPreviewImage = nil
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
        let activeFilterFlag = (mediaMode == .video) ? videoWorkspace.flagFilter.rawValue : flagFilter.rawValue
        let activeMinRating = (mediaMode == .video) ? videoWorkspace.minimumRating : minimumRating
        let activeThumbSize = (mediaMode == .video) ? videoWorkspace.thumbnailSize : thumbnailSize

        return CatalogDocument(
            version: 1,
            updatedAt: Date(),
            filterState: CatalogFilterState(
                flagFilter: activeFilterFlag,
                minimumRating: activeMinRating,
                thumbnailSize: activeThumbSize
            ),
            activePhotoID: activePhotoID,
            photos: photos.map { $0.toCatalogRecord() },
            videos: videoWorkspace.videos.map { $0.toCatalogRecord() },
            activeVideoID: videoWorkspace.activeVideoID,
            mediaMode: mediaMode,
            timeline: videoWorkspace.timeline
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
        histogramTask?.cancel()
        histogramTask = nil
        navigatorPreviewTask?.cancel()
        navigatorPreviewTask = nil
        cancelPrefetch()
        isRendering = false
    }

    private func clearAllLRUCaches() {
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

    private func publishCanvasCIImage(_ ciImage: CIImage?) {
        currentCanvasCIImage = ciImage
        let validImage: CIImage? = if let ciImage, !ciImage.extent.isEmpty, !ciImage.extent.isInfinite {
            ciImage
        } else {
            nil
        }

        let hasCanvas = (validImage != nil)
        if hasRenderedCanvas != hasCanvas {
            hasRenderedCanvas = hasCanvas
        }

        let nextSize: CGSize = validImage?.extent.size ?? .zero
        if abs(renderedImageSize.width - nextSize.width) > 0.5 ||
            abs(renderedImageSize.height - nextSize.height) > 0.5 {
            renderedImageSize = nextSize
        }

        let rubylith = activeRubylithMask
        let crop = activePhoto?.settings.crop ?? .none
        let showHL = showHighlightClipping
        let showSH = showShadowClipping
        let maskDir = workspaceDirectory
        let cropActive = isCropToolActive
        let fullscreen = isFullscreenPreview

        canvasFrameBus.update { state in
            state.ciImage = validImage
            state.rubylithMask = rubylith
            state.cropSettings = crop
            state.maskBaseDirectory = maskDir
            state.showHighlightClipping = showHL
            state.showShadowClipping = showSH
            state.isCropToolActive = cropActive
            state.isFullscreenPreview = fullscreen
        }
    }

    private func presentImmediateCachedPreviewIfAvailable(for photo: PhotoItem) {
        // Level 0 instant fallback so photo switches never flash a blank screen
        if let thumb = photo.thumbnail {
            navigatorPreviewImage = thumb
            publishCanvasCIImage(CIImage(cgImage: thumb))
        } else {
            navigatorPreviewImage = nil
            publishCanvasCIImage(nil)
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
        // Keep maxPixelSize stable across drag vs release so EditPipeline's persistent GPU base MTLTexture always hits.
        let maxPixelSize = fittedLongEdge(for: photo, settings: effectiveSettings)
        let isDrag = isDraggingSlider && !immediatePreview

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
                let isInteractive = request.isInteractiveDrag

                if !isInteractive && !self.hasRenderedCanvas {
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
                let currentEdge = max(self.renderedImageSize.width, self.renderedImageSize.height)
                if !isInteractive &&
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
                        self.publishCanvasCIImage(CIImage(cgImage: embeddedCG))
                        if self.navigatorPreviewImage == nil {
                            self.navigatorPreviewImage = embeddedCG
                        }
                        self.isRendering = false
                    }
                }

                self.touchHalfDecodeLRU(request.photo)

                let ciImage: CIImage? = await Task.detached(priority: .userInitiated) { () -> CIImage? in
                    if Task.isCancelled { return nil }
                    do {
                        let quality = RenderQuality.preview(maxPixelSize: maxPixelSize)
                        return try pipeline.renderForDisplay(
                            effectiveSettings,
                            quality: quality,
                            includeCrop: !uncropped,
                            overlays: .init(),
                            interactive: isInteractive
                        )
                    } catch {
                        return nil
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

                if let ciImage {
                    self.fullQualityRenderedKey = nil
                    self.publishCanvasCIImage(ciImage)
                    self.scheduleHistogramUpdate(
                        from: ciImage,
                        photoID: request.photo.id,
                        generation: request.generation,
                        isInteractiveDrag: isInteractive
                    )
                    if !isInteractive {
                        self.scheduleNavigatorPreviewUpdate(
                            from: ciImage,
                            photoID: request.photo.id,
                            generation: request.generation
                        )
                    }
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

    private func scheduleHistogramUpdate(
        from ciImage: CIImage,
        photoID: UUID,
        generation: UInt64,
        isInteractiveDrag: Bool
    ) {
        let now = CFAbsoluteTimeGetCurrent()
        if isInteractiveDrag && (now - lastHistogramTime) < 0.15 {
            return
        }
        lastHistogramTime = now

        histogramTask?.cancel()
        histogramTask = Task { [weak self] in
            let hist = await Task.detached(priority: .utility) {
                if Task.isCancelled { return nil as Histogram? }
                return HistogramCalculator.compute(ciImage, context: .shared)
            }.value
            guard let self,
                  !Task.isCancelled,
                  let hist,
                  self.activeModule == .develop,
                  self.activePhotoID == photoID else {
                return
            }
            if self.renderGeneration == generation || self.isDraggingSlider {
                self.histogram = hist
            }
        }
    }

    private func scheduleNavigatorPreviewUpdate(
        from ciImage: CIImage,
        photoID: UUID,
        generation: UInt64
    ) {
        navigatorPreviewTask?.cancel()
        navigatorPreviewTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(80))
            } catch {
                return
            }
            guard let self,
                  !Task.isCancelled,
                  !self.isDraggingSlider,
                  self.activeModule == .develop,
                  self.activePhotoID == photoID,
                  self.renderGeneration == generation else {
                return
            }

            let thumbCG: CGImage? = await Task.detached(priority: .utility) {
                if Task.isCancelled { return nil }
                let extent = ciImage.extent
                guard !extent.isEmpty, !extent.isInfinite, extent.width >= 1, extent.height >= 1 else {
                    return nil
                }
                let maxEdge: CGFloat = 480
                let longEdge = max(extent.width, extent.height)
                let scaled: CIImage
                if longEdge > maxEdge {
                    let factor = maxEdge / longEdge
                    scaled = ciImage
                        .transformed(by: CGAffineTransform(scaleX: factor, y: factor))
                        .cropped(to: CGRect(
                            x: floor(extent.minX * factor),
                            y: floor(extent.minY * factor),
                            width: max(1, floor(extent.width * factor)),
                            height: max(1, floor(extent.height * factor))
                        ))
                } else {
                    scaled = ciImage
                }
                guard !Task.isCancelled else { return nil }
                return RenderContext.shared.ciContext.createCGImage(
                    scaled,
                    from: scaled.extent,
                    format: .RGBA8,
                    colorSpace: RenderContext.shared.displayColorSpace
                )
            }.value

            guard !Task.isCancelled,
                  self.activeModule == .develop,
                  self.activePhotoID == photoID,
                  self.renderGeneration == generation,
                  let thumbCG else {
                return
            }
            self.navigatorPreviewImage = thumbCG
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
        if fullQualityRenderedKey == key && hasRenderedCanvas {
            return
        }

        fullRenderTask?.cancel()
        cancelPrefetch()

        let generation = existingGeneration ?? renderGeneration
        let targetPhotoID = photo.id
        let needsHistogram = (self.histogram == nil)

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

            guard let pipeline = await self.ensureSourceLoaded(for: photo) else { return }
            guard !Task.isCancelled,
                  self.renderGeneration == generation,
                  self.activePhotoID == targetPhotoID else { return }

            self.touchFullDecodeLRU(photo)
            self.isRendering = true

            // Zero-copy 1:1 GPU CIImage — MTKView evaluates only visible viewport pixels on GPU at 60-120fps.
            let fullCI: CIImage? = await Task.detached(priority: .userInitiated) { () -> CIImage? in
                if Task.isCancelled { return nil }
                do {
                    return try pipeline.renderForDisplay(
                        effectiveSettings,
                        quality: .full,
                        includeCrop: true,
                        overlays: .init(),
                        interactive: false
                    )
                } catch {
                    return nil
                }
            }.value

            guard !Task.isCancelled,
                  self.renderGeneration == generation,
                  self.activePhotoID == targetPhotoID else {
                if self.activePhotoID == targetPhotoID && self.isRendering {
                    self.isRendering = false
                }
                return
            }

            if let fullCI {
                self.fullQualityRenderedKey = key
                self.publishCanvasCIImage(fullCI)
                if needsHistogram {
                    self.scheduleHistogramUpdate(
                        from: fullCI,
                        photoID: targetPhotoID,
                        generation: generation,
                        isInteractiveDrag: false
                    )
                }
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

            // 1. Prewarm GPU preview base textures for N+1, N-1
            for neighbor in level1Neighbors.prefix(2) {
                if Task.isCancelled || self.isPreviewRenderInFlight { return }
                await self.prefetchPreview(for: neighbor, level: .standard, showBeforeAfter: showBA)
            }

            // 2. Prewarm 1:1 GPU base texture for current photo N so zoom is instantaneous
            if !Task.isCancelled && !self.isPreviewRenderInFlight {
                await self.prefetchPreview(for: currentItem, level: .full, showBeforeAfter: showBA)
            }

            // 3. Prewarm GPU preview base texture for N+2
            if level1Neighbors.count > 2, !Task.isCancelled, !self.isPreviewRenderInFlight {
                await self.prefetchPreview(for: level1Neighbors[2], level: .standard, showBeforeAfter: showBA)
            }

            // 4. Prewarm 1:1 GPU base texture for N+1 if completely idle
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

        guard let pipeline = await ensureSourceLoaded(for: item),
              !Task.isCancelled,
              activeModule == .develop,
              !isDraggingSlider,
              !isPinchingZoom else { return }

        let settings = showBeforeAfter ? EditSettings.default : item.settings
        let quality: RenderQuality
        switch level {
        case .standard:
            touchHalfDecodeLRU(item)
            quality = .preview(maxPixelSize: fittedLongEdge(for: item, settings: settings))
        case .full:
            touchFullDecodeLRU(item)
            quality = .full
        }

        let priority: TaskPriority = (level == .standard) ? .utility : .background
        await Task.detached(priority: priority) {
            if Task.isCancelled { return }
            try? pipeline.prewarmBaseTexture(quality: quality, settings: settings)
        }.value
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
