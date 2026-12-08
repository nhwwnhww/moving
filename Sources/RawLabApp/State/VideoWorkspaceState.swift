import AppKit
import EditEngine
import Foundation
import UniformTypeIdentifiers
import VideoEngine

enum MediaBinSortOrder: String, CaseIterable, Identifiable {
    case captureDateAscending
    case captureDateDescending
    case filename

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .captureDateAscending: "Capture Time ↑"
        case .captureDateDescending: "Capture Time ↓"
        case .filename: "Filename"
        }
    }
}

/// `@MainActor` isolated state container for Video Mode (Plan A isolation).
/// Owns video catalog items, PR-style dual-track timeline, lazy Metal engine lifecycle,
/// async LUT pre-warm/validation, background metadata probing, and safe clip unload/deletion.
@MainActor
final class VideoWorkspaceState: ObservableObject {
    @Published var videos: [VideoItem] = []
    @Published var activeVideoID: UUID? {
        didSet {
            if !isRestoring && oldValue != activeVideoID {
                onCatalogDirty?()
            }
        }
    }
    @Published var selectedVideoIDs: Set<UUID> = []

    @Published var flagFilter: FlagFilter = .all {
        didSet {
            if !isRestoring && oldValue != flagFilter {
                onCatalogDirty?()
            }
        }
    }
    @Published var minimumRating: Int = 0 {
        didSet {
            if !isRestoring && oldValue != minimumRating {
                onCatalogDirty?()
            }
        }
    }
    @Published var thumbnailSize: Double = 180 {
        didSet {
            if !isRestoring && abs(oldValue - thumbnailSize) > 0.5 {
                onCatalogDirty?()
            }
        }
    }
    @Published var searchText: String = ""
    @Published var filterOnlyCLog3: Bool = false
    @Published var filterOnly10Bit: Bool = false

    @Published var waveformMode: WaveformDisplayMode = .luma
    @Published var isWaveformVisible: Bool = true
    @Published var activeOutputColorSpace: VideoOutputColorSpace = .rec709
    @Published var lutErrorMessage: String?
    @Published var rendererErrorMessage: String?

    @Published var developTab: VideoDevelopTab = .edit {
        didSet {
            if !isRestoring && oldValue != developTab {
                if developTab != .edit && isEditingCrop {
                    isEditingCrop = false
                    syncCropToRenderer()
                }
                if developTab == .color {
                    if let playingID = playingTimelineClipID,
                       activeTimelineClipID == nil {
                        activeTimelineClipID = playingID
                        selectedTimelineClipIDs = [playingID]
                    }
                }
            }
        }
    }
    @Published var isEditingCrop: Bool = false
    @Published var timeline: VideoTimelineSequence = VideoTimelineSequence() {
        didSet {
            if !isRestoring {
                onCatalogDirty?()
            }
        }
    }
    @Published var selectedTimelineClipIDs: Set<UUID> = []
    @Published var activeTimelineClipID: UUID?
    @Published var playingTimelineClipID: UUID?
    @Published var mediaBinSortOrder: MediaBinSortOrder = .captureDateAscending

    private(set) var renderer: VideoMetalRenderer?
    private(set) var playerController: VideoPlayerController?
    let hoverScrubService: VideoHoverScrubService
    let metadataExtractor: VideoMetadataExtractor

    private var didAttemptEngineInit = false
    private(set) var isDevelopActive = false
    private var loadedCompositionSegments: [CompositionSegment] = []
    private var lutURLCache: [VideoLUTReference: URL] = [:]
    private var lutScopedURLs: [URL] = []
    private var isRestoring = false
    private var lutPrewarmTask: Task<Void, Never>?
    private var metadataLoadTask: Task<Void, Never>?

    private struct TimelineSnapshot {
        let timeline: VideoTimelineSequence
        let selectedIDs: Set<UUID>
        let activeID: UUID?
    }

    private static let maxTimelineUndoDepth = 30
    private var timelineUndoStack: [TimelineSnapshot] = []
    private var timelineRedoStack: [TimelineSnapshot] = []
    private var pendingTrimSnapshot: TimelineSnapshot?
    private var pendingCropSnapshot: TimelineSnapshot?

    var canUndoTimeline: Bool { !timelineUndoStack.isEmpty }
    var canRedoTimeline: Bool { !timelineRedoStack.isEmpty }

    var onCatalogDirty: (() -> Void)?
    var onOpenDevelop: (() -> Void)?
    var onRequestImport: (() -> Void)?
    var onRequestDeleteConfirmation: (([VideoItem], String) -> Void)?
    var onStatusToast: ((String) -> Void)?
    var workspaceDirectoryProvider: (() -> URL?)?

    init() {
        self.hoverScrubService = VideoHoverScrubService()
        self.metadataExtractor = VideoMetadataExtractor()
    }

    deinit {
        for scoped in lutScopedURLs {
            scoped.stopAccessingSecurityScopedResource()
        }
    }

    /// Lazily initializes Metal video renderer & player on first Video Mode entry so Photo-only
    /// launches incur zero MSL compilation overhead, while surfacing any Metal init error cleanly.
    func ensureEngineInitialized() {
        guard !didAttemptEngineInit else { return }
        didAttemptEngineInit = true
        do {
            let createdRenderer = try VideoMetalRenderer()
            let controller = VideoPlayerController(renderer: createdRenderer)
            controller.onRangeChanged = { [weak self] newRange in
                self?.updateActiveRange(newRange)
            }
            controller.onActiveSegmentChanged = { [weak self] clipID in
                self?.handlePlayheadEnteredClip(clipID)
            }
            createdRenderer.updateWaveformMode(waveformMode, isVisible: isWaveformVisible)
            // Notify SwiftUI observers that non-@Published `renderer`/`playerController` transitioned nil -> non-nil.
            objectWillChange.send()
            self.renderer = createdRenderer
            self.playerController = controller
            self.rendererErrorMessage = nil
        } catch {
            self.renderer = nil
            self.playerController = nil
            self.rendererErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Derived Collections

    var activeVideo: VideoItem? {
        guard let activeVideoID else { return nil }
        return videos.first(where: { $0.id == activeVideoID })
    }

    var filteredVideos: [VideoItem] {
        MediaFilterEngine.filter(videos, flagFilter: flagFilter, minimumRating: minimumRating)
    }

    var displayedVideos: [VideoItem] {
        let base = filteredVideos
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        return base.filter { clip in
            if filterOnlyCLog3 {
                let hint = clip.metadata?.logProfileHint ?? LogProfileHint.none
                let isLog = clip.grade.inputSpace.isLog || hint != LogProfileHint.none
                if !isLog { return false }
            }
            if filterOnly10Bit {
                let bitDepth = clip.metadata?.bitDepth ?? 0
                if bitDepth < 10 { return false }
            }
            if !query.isEmpty {
                let matchesFilename = clip.filename.lowercased().contains(query)
                let matchesCodec = clip.metadata?.codecDisplayName.lowercased().contains(query) ?? false
                let matchesCamera = clip.metadata.flatMap { VideoMetadataDisplay.cameraLabel($0)?.lowercased().contains(query) } ?? false
                if !matchesFilename && !matchesCodec && !matchesCamera {
                    return false
                }
            }
            return true
        }
    }

    var rejectedVideos: [VideoItem] {
        videos.filter { $0.flag == .reject }
    }

    var hasRejectedVideos: Bool {
        videos.contains { $0.flag == .reject }
    }

    var targetVideosForBatchAction: [VideoItem] {
        let selected = videos.filter { selectedVideoIDs.contains($0.id) }
        if !selected.isEmpty { return selected }
        if let active = activeVideo { return [active] }
        return []
    }

    var sortedBinVideos: [VideoItem] {
        switch mediaBinSortOrder {
        case .captureDateAscending:
            return videos.sorted {
                let d0 = $0.metadata?.captureDate ?? $0.importedAt
                let d1 = $1.metadata?.captureDate ?? $1.importedAt
                if d0 != d1 { return d0 < d1 }
                return $0.filename.localizedStandardCompare($1.filename) == .orderedAscending
            }
        case .captureDateDescending:
            return videos.sorted {
                let d0 = $0.metadata?.captureDate ?? $0.importedAt
                let d1 = $1.metadata?.captureDate ?? $1.importedAt
                if d0 != d1 { return d0 > d1 }
                return $0.filename.localizedStandardCompare($1.filename) == .orderedAscending
            }
        case .filename:
            return videos.sorted {
                $0.filename.localizedStandardCompare($1.filename) == .orderedAscending
            }
        }
    }

    var activeTimelineClip: TimelineClip? {
        let clips = timeline.v1Clips
        if let activeTimelineClipID,
           let found = clips.first(where: { $0.id == activeTimelineClipID }) {
            return found
        }
        if let playingTimelineClipID,
           let playing = clips.first(where: { $0.id == playingTimelineClipID }) {
            return playing
        }
        return clips.first
    }

    var playingTimelineClip: TimelineClip? {
        let clips = timeline.v1Clips
        if let playingTimelineClipID,
           let found = clips.first(where: { $0.id == playingTimelineClipID }) {
            return found
        }
        return activeTimelineClip
    }

    func sourceVideo(for clip: TimelineClip) -> VideoItem? {
        videos.first(where: { $0.id == clip.sourceVideoID })
    }

    func contextTargets(for video: VideoItem) -> [VideoItem] {
        MediaFilterEngine.contextTargets(for: video, in: videos, selectedIDs: selectedVideoIDs)
    }

    // MARK: - Catalog Restore & Import

    func resetForCatalogLoad() {
        isRestoring = true
        defer { isRestoring = false }
        metadataLoadTask?.cancel()
        metadataLoadTask = nil
        lutPrewarmTask?.cancel()
        lutPrewarmTask = nil
        playerController?.unload()
        loadedCompositionSegments = []
        lutErrorMessage = nil
        videos = []
        activeVideoID = nil
        selectedVideoIDs = []
        timeline = VideoTimelineSequence()
        selectedTimelineClipIDs = []
        activeTimelineClipID = nil
        playingTimelineClipID = nil
        timelineUndoStack = []
        timelineRedoStack = []
        pendingTrimSnapshot = nil
        pendingCropSnapshot = nil
        isEditingCrop = false
        searchText = ""
        filterOnlyCLog3 = false
        filterOnly10Bit = false
        activeOutputColorSpace = .rec709
        Task { [hoverScrubService] in
            await hoverScrubService.clearAll()
        }
    }

    func restore(
        videos restoredVideos: [VideoItem],
        activeVideoID savedActiveID: UUID?,
        timeline savedTimeline: VideoTimelineSequence,
        filterState: CatalogFilterState,
        workspaceDir: URL?
    ) {
        isRestoring = true
        videos = restoredVideos
        flagFilter = FlagFilter(rawValue: filterState.flagFilter) ?? .all
        minimumRating = max(0, min(5, filterState.minimumRating))
        thumbnailSize = max(120, min(340, filterState.thumbnailSize))

        if let savedActiveID, restoredVideos.contains(where: { $0.id == savedActiveID }) {
            activeVideoID = savedActiveID
        } else {
            activeVideoID = restoredVideos.first?.id
        }

        if let activeVideoID {
            selectedVideoIDs = [activeVideoID]
        } else {
            selectedVideoIDs = []
        }

        let validVideoIDs = Set(restoredVideos.map(\.id))
        var cleanTimeline = savedTimeline
        cleanTimeline.v1Clips = savedTimeline.v1Clips.filter { validVideoIDs.contains($0.sourceVideoID) }
        timeline = cleanTimeline
        let firstClipID = cleanTimeline.v1Clips.first?.id
        activeTimelineClipID = firstClipID
        playingTimelineClipID = firstClipID
        selectedTimelineClipIDs = firstClipID.map { [$0] } ?? []

        activeOutputColorSpace = activeTimelineClip?.grade.outputSpace ?? activeVideo?.grade.outputSpace ?? .rec709
        isRestoring = false

        if isDevelopActive {
            rebuildTimelineComposition(preservePlayhead: false, forceReload: true)
        }

        if !restoredVideos.isEmpty {
            loadVideosInBackground(prioritizedVideos(from: restoredVideos), workspaceDir: workspaceDir)
        }
    }

    func importVideoEntries(
        _ entries: [(url: URL, bookmark: Data?)],
        workspaceDir: URL?
    ) -> (added: [VideoItem], relinked: [VideoItem], skippedDuplicates: Int) {
        var existingByPath: [String: VideoItem] = [:]
        for item in videos {
            existingByPath[item.url.standardizedFileURL.path] = item
        }

        var newlyAdded: [VideoItem] = []
        var relinkedMissing: [VideoItem] = []
        var skippedDuplicates = 0
        var seenBatchPaths = Set<String>()

        for entry in entries {
            let stdURL = entry.url.standardizedFileURL
            let path = stdURL.path
            guard !seenBatchPaths.contains(path) else { continue }
            seenBatchPaths.insert(path)

            if let existing = existingByPath[path] {
                if existing.isMissing {
                    existing.updateOriginalLocation(
                        url: stdURL,
                        bookmarkData: entry.bookmark ?? existing.bookmarkData,
                        securityScopedURL: nil
                    )
                    existing.thumbnail = nil
                    existing.metadata = nil
                    relinkedMissing.append(existing)
                } else {
                    skippedDuplicates += 1
                }
            } else {
                let item = VideoItem(url: stdURL, bookmarkData: entry.bookmark)
                newlyAdded.append(item)
                existingByPath[path] = item
            }
        }

        if !newlyAdded.isEmpty {
            videos.append(contentsOf: newlyAdded)
            if activeVideoID == nil, let first = newlyAdded.first {
                activeVideoID = first.id
                selectedVideoIDs = [first.id]
                activeOutputColorSpace = first.grade.outputSpace
            }
        }

        let itemsToLoad = newlyAdded + relinkedMissing
        if !itemsToLoad.isEmpty {
            onCatalogDirty?()
            loadVideosInBackground(itemsToLoad, workspaceDir: workspaceDir)
            if isDevelopActive,
               let active = activeVideo,
               relinkedMissing.contains(where: { $0.id == active.id }) {
                rebuildTimelineComposition(preservePlayhead: true, forceReload: true)
            }
        }

        return (newlyAdded, relinkedMissing, skippedDuplicates)
    }

    private func prioritizedVideos(from list: [VideoItem]) -> [VideoItem] {
        guard let activeID = activeVideoID,
              let activeIdx = list.firstIndex(where: { $0.id == activeID }),
              activeIdx > 0 else {
            return list
        }
        var reordered = list
        let activeItem = reordered.remove(at: activeIdx)
        reordered.insert(activeItem, at: 0)
        return reordered
    }

    private func loadVideosInBackground(_ items: [VideoItem], workspaceDir: URL?) {
        let itemsNeedingWork = items.filter { $0.thumbnail == nil || $0.metadata == nil || $0.isMissing }
        guard !itemsNeedingWork.isEmpty else { return }

        let previousTask = metadataLoadTask
        metadataLoadTask = Task { [weak self] in
            _ = await previousTask?.value
            guard let self, !Task.isCancelled else { return }

            await withTaskGroup(of: Void.self) { group in
                var iterator = itemsNeedingWork.makeIterator()
                let maxConcurrent = 3

                for _ in 0..<maxConcurrent {
                    guard let next = iterator.next() else { break }
                    group.addTask { [weak self] in
                        await self?.loadSingleVideoMetadataAndPoster(next, workspaceDir: workspaceDir)
                    }
                }

                while await group.next() != nil {
                    if Task.isCancelled { break }
                    if let next = iterator.next() {
                        group.addTask { [weak self] in
                            await self?.loadSingleVideoMetadataAndPoster(next, workspaceDir: workspaceDir)
                        }
                    }
                }
            }
        }
    }

    private func loadSingleVideoMetadataAndPoster(_ item: VideoItem, workspaceDir: URL?) async {
        let url = item.url
        let videoID = item.id
        let existingThumb = item.thumbnail

        let diskThumb: CGImage? = if existingThumb == nil, let workspaceDir {
            await Task.detached(priority: .userInitiated) {
                CatalogStore.loadThumbnail(for: videoID, in: workspaceDir)
            }.value
        } else {
            existingThumb
        }

        if item.thumbnail == nil, let diskThumb {
            item.thumbnail = diskThumb
        }

        guard FileManager.default.fileExists(atPath: url.path) else {
            item.isMissing = true
            item.loadError = nil
            return
        }

        item.isMissing = false
        let needsPoster = (diskThumb == nil)
        let needsMetadata = (item.metadata == nil)

        var generatedThumb: CGImage?
        if needsPoster {
            generatedThumb = await metadataExtractor.extractPosterThumbnail(
                from: url,
                maxPixelSize: VideoMetadataExtractor.defaultPosterMaxPixelSize
            )
            if let generatedThumb {
                item.thumbnail = generatedThumb
                if let workspaceDir {
                    Task.detached(priority: .utility) {
                        try? CatalogStore.saveThumbnail(generatedThumb, for: videoID, in: workspaceDir)
                    }
                }
            }
        }

        if needsMetadata {
            do {
                let probed = try await metadataExtractor.extractMetadata(from: url)
                item.metadata = probed
                item.loadError = nil
                applyAutoLogInputIfUntouched(to: item, metadata: probed)
                syncProbedMetadataIntoTimeline(for: item, metadata: probed)
            } catch {
                item.loadError = error.localizedDescription
            }
        }

        onCatalogDirty?()
    }

    private func syncProbedMetadataIntoTimeline(for item: VideoItem, metadata: VideoAssetMetadata) {
        var clips = timeline.v1Clips
        var didChange = false
        let actualDuration = metadata.durationSeconds

        for idx in clips.indices where clips[idx].sourceVideoID == item.id {
            if clips[idx].hasAudio != metadata.hasAudio {
                clips[idx].hasAudio = metadata.hasAudio
                didChange = true
            }
            if actualDuration.isFinite && actualDuration > TimelineClip.minimumDurationSeconds {
                if clips[idx].trimStartSeconds == 0 && abs(clips[idx].trimEndSeconds - 5.0) < 0.001 {
                    clips[idx].trimEndSeconds = actualDuration
                    didChange = true
                } else if clips[idx].trimEndSeconds > actualDuration {
                    clips[idx].trimEndSeconds = max(
                        clips[idx].trimStartSeconds + TimelineClip.minimumDurationSeconds,
                        actualDuration
                    )
                    didChange = true
                }
            }
            if clips[idx].grade.isDefault && !item.grade.isDefault {
                clips[idx].grade = item.grade
                didChange = true
            }
        }

        if didChange {
            timeline.v1Clips = clips
            if isDevelopActive {
                rebuildTimelineComposition(preservePlayhead: true)
            }
        }
    }

    private func applyAutoLogInputIfUntouched(to item: VideoItem, metadata: VideoAssetMetadata) {
        guard metadata.logProfileHint == .canonLog3Probable || metadata.logProfileHint == .canonLog3Confirmed,
              item.grade.isDefault else {
            return
        }
        let suggestedInput: VideoInputColorSpace =
            (metadata.colorPrimaries?.contains("2020") == true)
            ? .canonLog3Rec2020Gamut
            : .canonLog3CinemaGamut

        var updated = item.grade
        updated.inputSpace = suggestedInput
        item.grade = updated

        if item.id == activeVideoID {
            activeOutputColorSpace = updated.outputSpace
            if isDevelopActive {
                prewarmAndApplyGrade(for: item)
            }
        }
    }

    // MARK: - Selection & Navigation

    func selectVideo(_ item: VideoItem, commandDown: Bool = false, shiftDown: Bool = false) {
        let previousActiveID = activeVideoID
        MediaFilterEngine.applySelection(
            item: item,
            in: filteredVideos,
            selectedIDs: &selectedVideoIDs,
            activeID: &activeVideoID,
            commandDown: commandDown,
            shiftDown: shiftDown
        )

        if let active = activeVideo {
            activeOutputColorSpace = active.grade.outputSpace
            if isDevelopActive && previousActiveID != active.id {
                rebuildTimelineComposition(preservePlayhead: false)
            }
        }
    }

    func selectAllVideos(inDevelop: Bool = false) {
        let targets = inDevelop ? (filteredVideos.isEmpty ? videos : filteredVideos) : displayedVideos
        let previousActiveID = activeVideoID
        MediaFilterEngine.selectAll(
            in: targets,
            selectedIDs: &selectedVideoIDs,
            activeID: &activeVideoID
        )

        if let active = activeVideo {
            activeOutputColorSpace = active.grade.outputSpace
            if isDevelopActive && previousActiveID != active.id {
                rebuildTimelineComposition(preservePlayhead: false)
            }
        }
    }

    func openInDevelop(_ item: VideoItem) {
        if !selectedVideoIDs.contains(item.id) {
            selectedVideoIDs = [item.id]
        }
        activeVideoID = item.id
        if let existingClip = timeline.v1Clips.first(where: { $0.sourceVideoID == item.id }) {
            activeTimelineClipID = existingClip.id
            selectedTimelineClipIDs = [existingClip.id]
            activeOutputColorSpace = existingClip.grade.outputSpace
        } else {
            appendVideoToTimeline(item)
        }
        onOpenDevelop?()
    }

    func selectNextVideo() {
        if let next = MediaFilterEngine.neighborItem(
            offset: 1,
            in: filteredVideos,
            all: videos,
            activeID: activeVideoID
        ) {
            selectVideo(next)
        }
    }

    func selectPreviousVideo() {
        if let previous = MediaFilterEngine.neighborItem(
            offset: -1,
            in: filteredVideos,
            all: videos,
            activeID: activeVideoID
        ) {
            selectVideo(previous)
        }
    }

    // MARK: - Rating & Flags

    func setRating(_ rating: Int, for item: VideoItem? = nil) {
        let targets = item.map { [$0] } ?? targetVideosForBatchAction
        guard !targets.isEmpty else { return }
        let clamped = max(0, min(5, rating))
        for target in targets {
            target.rating = clamped
        }
        objectWillChange.send()
        onCatalogDirty?()
    }

    func setFlag(_ flag: PickFlag, for item: VideoItem? = nil) {
        let targets = item.map { [$0] } ?? targetVideosForBatchAction
        guard !targets.isEmpty else { return }
        for target in targets {
            target.flag = flag
        }
        objectWillChange.send()
        onCatalogDirty?()
    }

    // MARK: - Timeline Editing & Undo/Redo (V1 / A1)

    private func makeTimelineSnapshot() -> TimelineSnapshot {
        TimelineSnapshot(
            timeline: timeline,
            selectedIDs: selectedTimelineClipIDs,
            activeID: activeTimelineClipID
        )
    }

    private func pushTimelineUndoSnapshot(_ snapshot: TimelineSnapshot? = nil) {
        let entry = snapshot ?? makeTimelineSnapshot()
        timelineUndoStack.append(entry)
        if timelineUndoStack.count > Self.maxTimelineUndoDepth {
            timelineUndoStack.removeFirst(timelineUndoStack.count - Self.maxTimelineUndoDepth)
        }
        timelineRedoStack.removeAll()
        objectWillChange.send()
    }

    func undoTimeline() {
        guard let snapshot = timelineUndoStack.popLast() else { return }
        timelineRedoStack.append(makeTimelineSnapshot())
        restoreTimelineSnapshot(snapshot)
    }

    func redoTimeline() {
        guard let snapshot = timelineRedoStack.popLast() else { return }
        timelineUndoStack.append(makeTimelineSnapshot())
        restoreTimelineSnapshot(snapshot)
    }

    private func restoreTimelineSnapshot(_ snapshot: TimelineSnapshot) {
        let validVideoIDs = Set(videos.map(\.id))
        var restored = snapshot.timeline
        restored.v1Clips = restored.v1Clips.filter { validVideoIDs.contains($0.sourceVideoID) }
        timeline = restored

        let validClipIDs = Set(restored.v1Clips.map(\.id))
        selectedTimelineClipIDs = snapshot.selectedIDs.intersection(validClipIDs)
        if let active = snapshot.activeID, validClipIDs.contains(active) {
            activeTimelineClipID = active
        } else {
            activeTimelineClipID = restored.v1Clips.first?.id
        }
        if selectedTimelineClipIDs.isEmpty, let activeTimelineClipID {
            selectedTimelineClipIDs = [activeTimelineClipID]
        }
        if let activeTimelineClip = activeTimelineClip {
            activeOutputColorSpace = activeTimelineClip.grade.outputSpace
        }
        syncCropToRenderer()
        objectWillChange.send()
        if isDevelopActive {
            rebuildTimelineComposition(preservePlayhead: true, forceReload: true)
        }
    }

    func appendVideoToTimeline(_ video: VideoItem, at index: Int? = nil) {
        pushTimelineUndoSnapshot()
        let duration = video.metadata?.durationSeconds
        let safeEnd = (duration.map { $0.isFinite && $0 > TimelineClip.minimumDurationSeconds ? $0 : 5.0 }) ?? 5.0
        let newClip = TimelineClip(
            sourceVideoID: video.id,
            trimStartSeconds: 0,
            trimEndSeconds: safeEnd,
            grade: video.grade,
            hasAudio: video.metadata?.hasAudio ?? true
        )
        var clips = timeline.v1Clips
        let clampedIndex = index.map { max(0, min(clips.count, $0)) } ?? clips.count
        clips.insert(newClip, at: clampedIndex)
        timeline.v1Clips = clips
        activeVideoID = video.id
        activeTimelineClipID = newClip.id
        selectedTimelineClipIDs = [newClip.id]
        if playingTimelineClipID == nil {
            playingTimelineClipID = newClip.id
        }
        activeOutputColorSpace = newClip.grade.outputSpace
        if isDevelopActive {
            rebuildTimelineComposition(preservePlayhead: true)
        }
    }

    func moveTimelineClip(id: UUID, toIndex destination: Int) {
        var clips = timeline.v1Clips
        guard let fromIndex = clips.firstIndex(where: { $0.id == id }) else { return }
        let clampedDest = max(0, min(clips.count - 1, destination))
        guard fromIndex != clampedDest else { return }
        pushTimelineUndoSnapshot()
        let moving = clips.remove(at: fromIndex)
        clips.insert(moving, at: clampedDest)
        timeline.v1Clips = clips
        if isDevelopActive {
            rebuildTimelineComposition(preservePlayhead: true)
        }
    }

    func trimTimelineClip(id: UUID, trimStart: Double, trimEnd: Double, commitComposition: Bool) {
        if pendingTrimSnapshot == nil {
            pendingTrimSnapshot = makeTimelineSnapshot()
        }
        var clips = timeline.v1Clips
        guard let idx = clips.firstIndex(where: { $0.id == id }) else { return }
        let maxDuration = sourceVideo(for: clips[idx])?.metadata?.durationSeconds ?? max(clips[idx].trimEndSeconds, 600.0)
        let clampedStart = max(0, min(trimStart, maxDuration - TimelineClip.minimumDurationSeconds))
        let clampedEnd = max(clampedStart + TimelineClip.minimumDurationSeconds, min(trimEnd, maxDuration))
        clips[idx].trimStartSeconds = clampedStart
        clips[idx].trimEndSeconds = clampedEnd
        timeline.v1Clips = clips
        if commitComposition {
            if let snapshot = pendingTrimSnapshot {
                pendingTrimSnapshot = nil
                if snapshot.timeline != timeline {
                    pushTimelineUndoSnapshot(snapshot)
                }
            }
            if isDevelopActive {
                rebuildTimelineComposition(preservePlayhead: true)
            }
        }
    }

    func removeSelectedTimelineClips() {
        let targets: Set<UUID>
        if !selectedTimelineClipIDs.isEmpty {
            targets = selectedTimelineClipIDs
        } else if let activeTimelineClipID {
            targets = [activeTimelineClipID]
        } else {
            return
        }
        removeTimelineClips(targets, recordUndo: true)
    }

    func removeTimelineClips(_ ids: Set<UUID>, recordUndo: Bool = true) {
        guard !ids.isEmpty else { return }
        let existingIDs = Set(timeline.v1Clips.map(\.id))
        guard !existingIDs.isDisjoint(with: ids) else { return }
        if recordUndo {
            pushTimelineUndoSnapshot()
        }
        var clips = timeline.v1Clips
        clips.removeAll { ids.contains($0.id) }
        timeline.v1Clips = clips
        selectedTimelineClipIDs.subtract(ids)
        if let activeID = activeTimelineClipID, ids.contains(activeID) {
            activeTimelineClipID = clips.first?.id
        }
        if selectedTimelineClipIDs.isEmpty, let activeID = activeTimelineClipID {
            selectedTimelineClipIDs = [activeID]
        }
        if let playingID = playingTimelineClipID, ids.contains(playingID) {
            playingTimelineClipID = clips.first?.id
        }
        if isDevelopActive {
            rebuildTimelineComposition(preservePlayhead: true)
        }
    }

    func toggleTimelineAudioMute() {
        timeline.isAudioTrackMuted.toggle()
        if isDevelopActive {
            rebuildTimelineComposition(preservePlayhead: true)
        }
    }

    func selectTimelineClip(
        _ clipID: UUID,
        commandDown: Bool = false,
        shiftDown: Bool = false,
        seekToClipIfOutside: Bool = true
    ) {
        let clips = timeline.v1Clips
        guard let target = clips.first(where: { $0.id == clipID }) else { return }

        if shiftDown,
           let anchorID = activeTimelineClipID,
           let anchorIdx = clips.firstIndex(where: { $0.id == anchorID }),
           let targetIdx = clips.firstIndex(where: { $0.id == clipID }) {
            let range = min(anchorIdx, targetIdx)...max(anchorIdx, targetIdx)
            selectedTimelineClipIDs.formUnion(clips[range].map(\.id))
            activeTimelineClipID = clipID
        } else if commandDown {
            if selectedTimelineClipIDs.contains(clipID) {
                selectedTimelineClipIDs.remove(clipID)
                if activeTimelineClipID == clipID {
                    activeTimelineClipID = selectedTimelineClipIDs.first ?? clipID
                }
            } else {
                selectedTimelineClipIDs.insert(clipID)
                activeTimelineClipID = clipID
            }
        } else {
            selectedTimelineClipIDs = [clipID]
            activeTimelineClipID = clipID
        }

        if let source = sourceVideo(for: target) {
            activeVideoID = source.id
            selectedVideoIDs = [source.id]
        }

        if seekToClipIfOutside, !commandDown, !shiftDown, let player = playerController {
            let now = player.currentTimeSeconds
            if now < target.timelineStartSeconds || now >= target.timelineEndSeconds {
                player.seek(toSeconds: target.timelineStartSeconds, exact: true)
            } else {
                handlePlayheadEnteredClip(target.id)
            }
        }
    }

    func selectTimelineClipsInMarquee(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        selectedTimelineClipIDs = ids
        if let current = activeTimelineClipID, ids.contains(current) {
            return
        }
        if let firstMatch = timeline.v1Clips.first(where: { ids.contains($0.id) }) {
            activeTimelineClipID = firstMatch.id
            if let source = sourceVideo(for: firstMatch) {
                activeVideoID = source.id
            }
        }
    }

    // MARK: - Grading, LUT & Range

    func updateActiveTimelineGrade(_ mutate: (inout VideoGradeSettings) -> Void) {
        let targetIDs: Set<UUID>
        if developTab == .color && !selectedTimelineClipIDs.isEmpty {
            targetIDs = selectedTimelineClipIDs
        } else if let activeID = activeTimelineClip?.id {
            targetIDs = [activeID]
        } else {
            guard let active = activeVideo else { return }
            var updated = active.grade
            mutate(&updated)
            updateActiveGrade(updated)
            return
        }

        var clips = timeline.v1Clips
        var updatedPlayingClip: TimelineClip?
        var updatedInspectorClip: TimelineClip?

        for idx in clips.indices where targetIDs.contains(clips[idx].id) {
            mutate(&clips[idx].grade)
            if clips[idx].grade.inputSpace.isLog,
               let source = sourceVideo(for: clips[idx]),
               var meta = source.metadata,
               meta.logProfileHint != .canonLog3Confirmed {
                meta.logProfileHint = .canonLog3Confirmed
                source.metadata = meta
            }
            if clips[idx].id == playingTimelineClipID {
                updatedPlayingClip = clips[idx]
            }
            if clips[idx].id == activeTimelineClipID {
                updatedInspectorClip = clips[idx]
            }
        }

        timeline.v1Clips = clips
        if let activeID = activeTimelineClip?.id,
           let clip = clips.first(where: { $0.id == activeID }),
           let source = sourceVideo(for: clip) {
            source.grade = clip.grade
        }

        if let playing = updatedPlayingClip {
            if activeOutputColorSpace != playing.grade.outputSpace {
                activeOutputColorSpace = playing.grade.outputSpace
            }
            prewarmAndApplyGrade(playing.grade, forClipID: playing.id)
        } else if let inspector = updatedInspectorClip, playingTimelineClipID == nil {
            if activeOutputColorSpace != inspector.grade.outputSpace {
                activeOutputColorSpace = inspector.grade.outputSpace
            }
            prewarmAndApplyGrade(inspector.grade, forClipID: inspector.id)
        }
    }

    func updateActiveGrade(_ newGrade: VideoGradeSettings) {
        updateActiveTimelineGrade { $0 = newGrade }
    }

    /// Resets Color Management (CST) settings only, preserving any loaded `.cube` LUT and Primary grade.
    func resetActiveColorManagement() {
        updateActiveTimelineGrade { grade in
            grade.inputSpace = VideoGradeSettings.default.inputSpace
            grade.outputSpace = VideoGradeSettings.default.outputSpace
            grade.toneMapping = VideoGradeSettings.default.toneMapping
        }
    }

    func resetActiveBasic() {
        updateActiveTimelineGrade { grade in
            grade.primary.resetBasic()
        }
    }

    func resetActiveWheels() {
        updateActiveTimelineGrade { grade in
            grade.primary.resetWheels()
        }
    }

    func resetActiveGrade() {
        lutPrewarmTask?.cancel()
        lutPrewarmTask = nil
        lutErrorMessage = nil
        updateActiveTimelineGrade { $0 = .default }
    }

    func applySuggestedCanonLog3Input() {
        let targetClip = activeTimelineClip
        let source = targetClip.flatMap { sourceVideo(for: $0) } ?? activeVideo
        let suggested: VideoInputColorSpace = (source?.metadata?.colorPrimaries?.contains("2020") == true)
            ? .canonLog3Rec2020Gamut
            : .canonLog3CinemaGamut
        updateActiveTimelineGrade { $0.inputSpace = suggested }
    }

    func chooseLUTViaPanel() {
        guard activeTimelineClip != nil || activeVideo != nil else { return }
        let panel = NSOpenPanel()
        panel.title = "Select .cube 3D LUT"
        panel.prompt = "Load LUT"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let cubeType = UTType(filenameExtension: "cube") {
            panel.allowedContentTypes = [cubeType]
        }

        guard panel.runModal() == .OK, let selectedURL = panel.url?.standardizedFileURL else {
            return
        }

        let bookmark = CatalogStore.createBookmark(for: selectedURL)
        let ref = VideoLUTReference(originalPath: selectedURL.path, bookmarkData: bookmark)
        updateActiveTimelineGrade { $0.lut = ref }
    }

    func clearActiveLUT() {
        lutPrewarmTask?.cancel()
        lutPrewarmTask = nil
        lutErrorMessage = nil
        updateActiveTimelineGrade { $0.lut = nil }
    }

    func updateActiveRange(_ newRange: VideoClipRange) {
        guard let active = activeVideo else { return }
        active.range = newRange
        onCatalogDirty?()
    }

    // MARK: - Crop (Edit Mode)

    func setCropEditing(_ editing: Bool) {
        guard isEditingCrop != editing else { return }
        isEditingCrop = editing
        syncCropToRenderer()
    }

    func toggleCropEditing() {
        setCropEditing(!isEditingCrop)
    }

    func updateActiveTimelineCrop(_ newCrop: VideoCropSettings, commitUndo: Bool) {
        guard let targetID = activeTimelineClip?.id else { return }
        if pendingCropSnapshot == nil {
            pendingCropSnapshot = makeTimelineSnapshot()
        }
        var clips = timeline.v1Clips
        guard let idx = clips.firstIndex(where: { $0.id == targetID }) else { return }
        clips[idx].crop = newCrop
        timeline.v1Clips = clips
        syncCropToRenderer()
        if commitUndo {
            if let snapshot = pendingCropSnapshot {
                pendingCropSnapshot = nil
                if snapshot.timeline != timeline {
                    pushTimelineUndoSnapshot(snapshot)
                }
            }
        }
    }

    func applyCropAspectPreset(_ preset: VideoCropAspectRatio) {
        guard let clip = activeTimelineClip else { return }
        let meta = sourceVideo(for: clip)?.metadata
        let sourceAspect: Double
        if let meta, meta.pixelWidth > 0, meta.pixelHeight > 0 {
            sourceAspect = Double(meta.pixelWidth) / Double(meta.pixelHeight)
        } else {
            sourceAspect = 16.0 / 9.0
        }
        let centered = VideoCropSettings.centered(for: preset, sourceAspect: sourceAspect)
        updateActiveTimelineCrop(centered, commitUndo: true)
    }

    func resetActiveTimelineCrop() {
        updateActiveTimelineCrop(.full, commitUndo: true)
    }

    private func syncCropToRenderer() {
        let targetClip = isEditingCrop ? activeTimelineClip : playingTimelineClip
        let crop = targetClip?.crop ?? .full
        renderer?.updateCrop(crop, isEditingCrop: isEditingCrop)
    }

    func setWaveformMode(_ mode: WaveformDisplayMode) {
        waveformMode = mode
        renderer?.updateWaveformMode(mode, isVisible: isWaveformVisible)
    }

    func setWaveformVisible(_ visible: Bool) {
        isWaveformVisible = visible
        renderer?.updateWaveformMode(waveformMode, isVisible: visible)
    }

    private func handlePlayheadEnteredClip(_ clipID: UUID) {
        playingTimelineClipID = clipID
        guard let clip = timeline.v1Clips.first(where: { $0.id == clipID }) else { return }
        if activeOutputColorSpace != clip.grade.outputSpace {
            activeOutputColorSpace = clip.grade.outputSpace
        }
        syncCropToRenderer()
        prewarmAndApplyGrade(clip.grade, forClipID: clip.id)
    }

    private func resolveLUTURL(for grade: VideoGradeSettings) -> URL? {
        guard let ref = grade.lut else { return nil }
        if let cached = lutURLCache[ref] {
            return cached
        }
        let resolvedURL: URL
        if let bookmark = ref.bookmarkData,
           let resolved = CatalogStore.resolveBookmark(bookmark) {
            if resolved.isSecurityScoped,
               resolved.url.startAccessingSecurityScopedResource() {
                lutScopedURLs.append(resolved.url)
            }
            resolvedURL = resolved.url.standardizedFileURL
        } else {
            resolvedURL = URL(fileURLWithPath: ref.originalPath).standardizedFileURL
        }
        lutURLCache[ref] = resolvedURL
        return resolvedURL
    }

    private func prewarmAndApplyGrade(for item: VideoItem) {
        let lutURL = item.resolveLUTURL()
        renderer?.updateGrade(item.grade, lutURL: lutURL)
    }

    private func prewarmAndApplyGrade(_ grade: VideoGradeSettings, forClipID clipID: UUID) {
        let lutURL = resolveLUTURL(for: grade)
        renderer?.updateGrade(grade, lutURL: lutURL)

        guard let lutURL else {
            lutPrewarmTask?.cancel()
            lutPrewarmTask = nil
            lutErrorMessage = nil
            return
        }

        if let renderer, renderer.lutCache.cachedTexture(for: lutURL) != nil {
            lutErrorMessage = nil
            return
        }

        lutPrewarmTask?.cancel()
        let targetLUTRef = grade.lut
        let activeRenderer = renderer

        lutPrewarmTask = Task { [weak self] in
            let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    if let activeRenderer {
                        _ = try activeRenderer.lutCache.texture(for: lutURL)
                    } else {
                        _ = try CubeLUTParser.parse(url: lutURL)
                    }
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }.value

            guard let self,
                  !Task.isCancelled,
                  let currentClip = self.timeline.v1Clips.first(where: { $0.id == clipID }),
                  currentClip.grade.lut == targetLUTRef else {
                return
            }

            switch result {
            case .success:
                self.lutErrorMessage = nil
                self.renderer?.updateGrade(currentClip.grade, lutURL: lutURL)
            case .failure(let error):
                self.lutErrorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Transport, Export & Lifecycle

    var canExportTimeline: Bool {
        timeline.v1Clips.contains { clip in
            guard let source = sourceVideo(for: clip) else { return false }
            return !source.isMissing
        }
    }

    var defaultExportOutputColorSpace: VideoOutputColorSpace {
        timeline.v1Clips.first?.grade.outputSpace ?? activeOutputColorSpace
    }

    func makeExportSegments() -> [VideoExportSegment] {
        let isAudioMuted = timeline.isAudioTrackMuted
        return timeline.v1Clips.compactMap { clip in
            guard let source = sourceVideo(for: clip), !source.isMissing else { return nil }
            return VideoExportSegment(
                clipID: clip.id,
                url: source.url,
                trimStartSeconds: clip.trimStartSeconds,
                trimEndSeconds: clip.trimEndSeconds,
                timelineStartSeconds: clip.timelineStartSeconds,
                grade: clip.grade,
                crop: clip.crop,
                lutURL: resolveLUTURL(for: clip.grade),
                metadata: source.metadata,
                hasAudio: clip.hasAudio,
                isAudioMuted: isAudioMuted
            )
        }
    }

    func handleTransport(_ command: TransportCommand) {
        playerController?.handle(command)
    }

    func pausePlayback() {
        playerController?.pause()
    }

    func activateForDevelop() {
        isDevelopActive = true
        ensureEngineInitialized()
        if activeVideoID == nil, let first = filteredVideos.first ?? videos.first {
            activeVideoID = first.id
            selectedVideoIDs = [first.id]
            activeOutputColorSpace = first.grade.outputSpace
        }
        if timeline.v1Clips.isEmpty, let seed = activeVideo ?? filteredVideos.first ?? videos.first {
            appendVideoToTimeline(seed)
            return
        }
        if activeTimelineClipID == nil, let firstClip = timeline.v1Clips.first {
            activeTimelineClipID = firstClip.id
            selectedTimelineClipIDs = [firstClip.id]
            playingTimelineClipID = firstClip.id
        }
        rebuildTimelineComposition(preservePlayhead: false, forceReload: loadedCompositionSegments.isEmpty)
    }

    func deactivateFromDevelop() {
        isDevelopActive = false
        if isEditingCrop {
            isEditingCrop = false
            syncCropToRenderer()
        }
        lutPrewarmTask?.cancel()
        lutPrewarmTask = nil
        playerController?.pause()
    }

    func releasePlaybackResources() {
        isDevelopActive = false
        lutPrewarmTask?.cancel()
        lutPrewarmTask = nil
        playerController?.unload()
        loadedCompositionSegments = []
        playingTimelineClipID = nil
        Task { [hoverScrubService] in
            await hoverScrubService.clearAll()
        }
    }

    private func rebuildTimelineComposition(preservePlayhead: Bool, forceReload: Bool = false) {
        guard isDevelopActive else { return }
        let isAudioMuted = timeline.isAudioTrackMuted
        let segments: [CompositionSegment] = timeline.v1Clips.compactMap { clip in
            guard let source = sourceVideo(for: clip), !source.isMissing else { return nil }
            return CompositionSegment(
                clipID: clip.id,
                url: source.url,
                trimStartSeconds: clip.trimStartSeconds,
                trimEndSeconds: clip.trimEndSeconds,
                timelineStartSeconds: clip.timelineStartSeconds,
                metadata: source.metadata,
                hasAudio: clip.hasAudio,
                isAudioMuted: isAudioMuted
            )
        }

        guard !segments.isEmpty else {
            if !loadedCompositionSegments.isEmpty {
                playerController?.unload()
                loadedCompositionSegments = []
            }
            playingTimelineClipID = nil
            lutPrewarmTask?.cancel()
            lutPrewarmTask = nil
            lutErrorMessage = nil
            return
        }

        if forceReload || loadedCompositionSegments != segments {
            loadedCompositionSegments = segments
            let preserveSeconds = preservePlayhead ? playerController?.currentTimeSeconds : nil
            playerController?.loadComposition(segments: segments, preserveTimeSeconds: preserveSeconds)
            renderer?.updateWaveformMode(waveformMode, isVisible: isWaveformVisible)
        }

        if let playing = playingTimelineClip {
            activeOutputColorSpace = playing.grade.outputSpace
            syncCropToRenderer()
            prewarmAndApplyGrade(playing.grade, forClipID: playing.id)
        }
    }

    // MARK: - Import, Relocate & Delete

    func requestImport() {
        onRequestImport?()
    }

    func relocateMissingVideo(_ item: VideoItem) {
        let panel = NSOpenPanel()
        panel.title = "Locate Original Clip \"\(item.filename)\""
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
        guard VideoSupportedFormats.isSupportedVideo(standardized) else {
            onStatusToast?("Unsupported video format: \(standardized.pathExtension)")
            return
        }

        let newBookmark = CatalogStore.createBookmark(for: standardized)
        item.updateOriginalLocation(url: standardized, bookmarkData: newBookmark, securityScopedURL: nil)
        item.thumbnail = nil
        item.metadata = nil
        onCatalogDirty?()

        loadVideosInBackground([item], workspaceDir: workspaceDirectoryProvider?())
        if isDevelopActive {
            rebuildTimelineComposition(preservePlayhead: true, forceReload: true)
        }
        onStatusToast?("Relocated: \(item.filename)")
    }

    func requestDeleteSelectedVideos() {
        let targets = targetVideosForBatchAction
        guard !targets.isEmpty else { return }
        requestDeleteVideos(targets)
    }

    func requestDeleteRejectedVideos() {
        let targets = rejectedVideos
        guard !targets.isEmpty else {
            onStatusToast?("No rejected clips")
            return
        }
        let title = targets.count == 1
            ? "Delete 1 Rejected Clip?"
            : "Delete \(targets.count) Rejected Clips?"
        onRequestDeleteConfirmation?(targets, title)
    }

    func requestDeleteVideos(_ targets: [VideoItem]) {
        guard !targets.isEmpty else { return }
        let title = targets.count == 1
            ? "Delete \"\(targets[0].filename)\"?"
            : "Delete \(targets.count) Clips?"
        onRequestDeleteConfirmation?(targets, title)
    }

    func removeVideosFromLibrary(_ targets: [VideoItem]) {
        guard !targets.isEmpty else { return }
        let workspaceDir = workspaceDirectoryProvider?()
        unloadPlaybackIfRemovingLoadedClip(targets)

        for target in targets {
            if let workspaceDir {
                CatalogStore.deleteThumbnail(for: target.id, in: workspaceDir)
            }
        }
        finalizeRemoval(of: targets)
        onStatusToast?("Removed \(targets.count) clip\(targets.count == 1 ? "" : "s") from library")
    }

    func moveVideosToTrash(_ targets: [VideoItem]) {
        guard !targets.isEmpty else { return }
        let fm = FileManager.default
        let workspaceDir = workspaceDirectoryProvider?()

        // Unload AVPlayer BEFORE trashing or releasing security-scoped resources on active clip.
        unloadPlaybackIfRemovingLoadedClip(targets)

        var trashed: [VideoItem] = []
        var firstError: String?

        for target in targets {
            do {
                if fm.fileExists(atPath: target.url.path) {
                    try fm.trashItem(at: target.url, resultingItemURL: nil)
                }
                trashed.append(target)
                if let workspaceDir {
                    CatalogStore.deleteThumbnail(for: target.id, in: workspaceDir)
                }
            } catch {
                if firstError == nil {
                    firstError = "\(target.filename): \(error.localizedDescription)"
                }
            }
        }

        if !trashed.isEmpty {
            finalizeRemoval(of: trashed)
        }

        if let firstError {
            if trashed.isEmpty {
                onStatusToast?("Could not move to Trash: \(firstError)")
            } else {
                onStatusToast?("Moved \(trashed.count) to Trash; failed: \(firstError)")
            }
        } else {
            onStatusToast?("Moved \(trashed.count) clip\(trashed.count == 1 ? "" : "s") to Trash")
        }
    }

    private func unloadPlaybackIfRemovingLoadedClip(_ targets: [VideoItem]) {
        let targetIDs = Set(targets.map(\.id))
        let affectsTimeline = timeline.v1Clips.contains { targetIDs.contains($0.sourceVideoID) }
        if affectsTimeline || loadedCompositionSegments.contains(where: { segment in
            timeline.v1Clips.contains(where: { $0.id == segment.clipID && targetIDs.contains($0.sourceVideoID) })
        }) {
            playerController?.unload()
            loadedCompositionSegments = []
            playingTimelineClipID = nil
        }
        if let activeVideoID, targetIDs.contains(activeVideoID) {
            lutPrewarmTask?.cancel()
            lutPrewarmTask = nil
            lutErrorMessage = nil
        }
        Task { [hoverScrubService] in
            for id in targetIDs {
                await hoverScrubService.invalidate(videoID: id)
            }
        }
    }

    private func finalizeRemoval(of targets: [VideoItem]) {
        let targetIDs = Set(targets.map(\.id))
        let activeWasRemoved = activeVideoID.map { targetIDs.contains($0) } ?? false
        let nextActiveID = MediaFilterEngine.nextActiveAfterRemoving(
            targetIDs: targetIDs,
            filtered: filteredVideos,
            all: videos,
            activeID: activeVideoID,
            preferFallbackInAll: isDevelopActive
        )

        videos.removeAll { targetIDs.contains($0.id) }
        selectedVideoIDs.subtract(targetIDs)

        let removedTimelineIDs = Set(timeline.v1Clips.filter { targetIDs.contains($0.sourceVideoID) }.map(\.id))
        if !removedTimelineIDs.isEmpty {
            removeTimelineClips(removedTimelineIDs, recordUndo: false)
        }

        if activeWasRemoved {
            activeVideoID = nextActiveID
            if let nextActiveID, selectedVideoIDs.isEmpty {
                selectedVideoIDs = [nextActiveID]
            }
            activeOutputColorSpace = activeTimelineClip?.grade.outputSpace ?? activeVideo?.grade.outputSpace ?? .rec709
            if isDevelopActive {
                rebuildTimelineComposition(preservePlayhead: false)
            }
        } else if activeVideoID == nil, let first = filteredVideos.first ?? videos.first {
            activeVideoID = first.id
            if selectedVideoIDs.isEmpty {
                selectedVideoIDs = [first.id]
            }
            activeOutputColorSpace = activeTimelineClip?.grade.outputSpace ?? first.grade.outputSpace
        }

        onCatalogDirty?()
    }
}
