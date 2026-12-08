import AVFoundation
import CoreMedia
import CoreVideo
import EditEngine
import Foundation
import os
import VideoToolbox

public enum VideoExportPreset: String, CaseIterable, Identifiable, Sendable {
    case hevc10Bit
    case proRes422

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .hevc10Bit: "HEVC 10-bit (H.265)"
        case .proRes422: "Apple ProRes 422"
        }
    }

    public var fileExtension: String {
        switch self {
        case .hevc10Bit: "mp4"
        case .proRes422: "mov"
        }
    }

    public var fileType: AVFileType {
        switch self {
        case .hevc10Bit: .mp4
        case .proRes422: .mov
        }
    }
}

public enum VideoExportRange: String, CaseIterable, Identifiable, Sendable {
    case fullTimeline
    case inOutRange

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .fullTimeline: "Entire Timeline"
        case .inOutRange: "In–Out Range"
        }
    }
}

public enum VideoExportResolution: String, CaseIterable, Identifiable, Sendable {
    case matchSource
    case uhd4K
    case hd1080p

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .matchSource: "Match Source"
        case .uhd4K: "4K (3840×2160)"
        case .hd1080p: "1080p (1920×1080)"
        }
    }

    public func resolvedDimensions(sourceWidth: Int, sourceHeight: Int) -> (width: Int, height: Int) {
        let safeW = max(2, sourceWidth - (sourceWidth % 2))
        let safeH = max(2, sourceHeight - (sourceHeight % 2))
        let targetLongEdge: Int
        switch self {
        case .matchSource:
            return (safeW, safeH)
        case .uhd4K:
            targetLongEdge = 3840
        case .hd1080p:
            targetLongEdge = 1920
        }
        let isPortrait = safeH > safeW
        let aspect = Double(safeW) / Double(safeH)
        let rawW: Int
        let rawH: Int
        if isPortrait {
            rawH = targetLongEdge
            rawW = Int((Double(targetLongEdge) * aspect).rounded())
        } else {
            rawW = targetLongEdge
            rawH = Int((Double(targetLongEdge) / max(aspect, 0.01)).rounded())
        }
        return (max(2, rawW - (rawW % 2)), max(2, rawH - (rawH % 2)))
    }
}

public enum VideoExportFrameRate: String, CaseIterable, Identifiable, Sendable {
    case matchSource
    case fps24
    case fps30
    case fps60

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .matchSource: "Match Source"
        case .fps24: "24 fps"
        case .fps30: "30 fps"
        case .fps60: "60 fps"
        }
    }

    public func resolvedFPS(sourceFPS: Double) -> Double {
        let safeSource = (sourceFPS.isFinite && sourceFPS > 0) ? sourceFPS : 24.0
        switch self {
        case .matchSource: return safeSource
        case .fps24: return 24.0
        case .fps30: return 30.0
        case .fps60: return 60.0
        }
    }
}

public struct VideoExportSegment: Sendable {
    public let clipID: UUID
    public let url: URL
    public let trimStartSeconds: Double
    public let trimEndSeconds: Double
    public let timelineStartSeconds: Double
    public let grade: VideoGradeSettings
    public let crop: VideoCropSettings
    public let lutURL: URL?
    public let metadata: VideoAssetMetadata?
    public let hasAudio: Bool
    public let isAudioMuted: Bool

    public var durationSeconds: Double {
        max(TimelineClip.minimumDurationSeconds, trimEndSeconds - trimStartSeconds)
    }

    public init(
        clipID: UUID,
        url: URL,
        trimStartSeconds: Double,
        trimEndSeconds: Double,
        timelineStartSeconds: Double,
        grade: VideoGradeSettings,
        crop: VideoCropSettings = .full,
        lutURL: URL?,
        metadata: VideoAssetMetadata?,
        hasAudio: Bool,
        isAudioMuted: Bool
    ) {
        self.clipID = clipID
        self.url = url
        self.trimStartSeconds = trimStartSeconds
        self.trimEndSeconds = trimEndSeconds
        self.timelineStartSeconds = timelineStartSeconds
        self.grade = grade
        self.crop = crop
        self.lutURL = lutURL
        self.metadata = metadata
        self.hasAudio = hasAudio
        self.isAudioMuted = isAudioMuted
    }
}

public struct VideoExportRequest: Sendable {
    public let segments: [VideoExportSegment]
    public let preset: VideoExportPreset
    public let resolution: VideoExportResolution
    public let frameRate: VideoExportFrameRate
    public let outputColorSpace: VideoOutputColorSpace
    public let exportRange: VideoExportRange
    public let inPointSeconds: Double?
    public let outPointSeconds: Double?
    public let outputURL: URL

    public init(
        segments: [VideoExportSegment],
        preset: VideoExportPreset,
        resolution: VideoExportResolution = .matchSource,
        frameRate: VideoExportFrameRate = .matchSource,
        outputColorSpace: VideoOutputColorSpace,
        exportRange: VideoExportRange,
        inPointSeconds: Double?,
        outPointSeconds: Double?,
        outputURL: URL
    ) {
        self.segments = segments
        self.preset = preset
        self.resolution = resolution
        self.frameRate = frameRate
        self.outputColorSpace = outputColorSpace
        self.exportRange = exportRange
        self.inPointSeconds = inPointSeconds
        self.outPointSeconds = outPointSeconds
        self.outputURL = outputURL
    }
}

public struct VideoExportProgress: Sendable {
    public let fraction: Double
    public let framesCompleted: Int
    public let estimatedFrames: Int
    public let elapsedSeconds: Double
    public let estimatedRemainingSeconds: Double?

    public init(
        fraction: Double,
        framesCompleted: Int,
        estimatedFrames: Int,
        elapsedSeconds: Double,
        estimatedRemainingSeconds: Double?
    ) {
        self.fraction = fraction
        self.framesCompleted = framesCompleted
        self.estimatedFrames = estimatedFrames
        self.elapsedSeconds = elapsedSeconds
        self.estimatedRemainingSeconds = estimatedRemainingSeconds
    }
}

public enum VideoExportError: LocalizedError, Sendable {
    case emptyTimeline
    case invalidRange
    case compositionFailed(String)
    case readerFailed(String)
    case writerFailed(String)
    case pixelBufferPoolUnavailable
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .emptyTimeline:
            "Timeline contains no valid video clips to export."
        case .invalidRange:
            "Selected In / Out export range is empty or invalid."
        case .compositionFailed(let reason):
            "Failed to build export timeline: \(reason)"
        case .readerFailed(let reason):
            "Video reader failed: \(reason)"
        case .writerFailed(let reason):
            "Hardware encoder failed: \(reason)"
        case .pixelBufferPoolUnavailable:
            "AVAssetWriter pixel buffer pool is unavailable."
        case .cancelled:
            "Export was cancelled."
        }
    }
}

/// Offline 10-bit zero-copy timeline exporter:
/// `AVMutableComposition` -> `AVAssetReader` (10-bit CVPixelBuffer) -> `VideoMetalRenderer`
/// (per-frame TimelineClip CST/LUT/Basic/Wheels) -> `AVAssetWriter` (VideoToolbox HEVC 10-bit / ProRes 422).
public final class VideoTimelineExporter: @unchecked Sendable {
    private static let defaultFrameRate: Double = 24.0
    private static let audioSampleRate: Double = 48_000
    private static let audioChannelCount: Int = 2
    private static let hevcAACBitRate: Int = 256_000
    private static let cacheFlushIntervalFrames: Int = 8
    private static let minBitRate: Int = 20_000_000
    private static let maxBitRate: Int = 120_000_000
    private static let bitsPerPixelFrameFactor: Double = 0.22

    private struct BuiltComposition {
        let composition: AVMutableComposition
        let videoTrack: AVAssetTrack
        let audioTrack: AVAssetTrack?
        let orientations: [UUID: VideoDisplayOrientation]
        let segmentSpans: [(segment: VideoExportSegment, start: Double, end: Double)]
        let width: Int
        let height: Int
        let nominalFPS: Double
        let totalDurationSeconds: Double
    }

    private let renderer: VideoMetalRenderer

    public init(renderer: VideoMetalRenderer) {
        self.renderer = renderer
    }

    public func export(
        _ request: VideoExportRequest,
        onProgress: @escaping @Sendable (VideoExportProgress) -> Void
    ) async throws -> URL {
        guard !request.segments.isEmpty else {
            throw VideoExportError.emptyTimeline
        }

        let built = try await buildComposition(from: request.segments)
        let targetDims = request.resolution.resolvedDimensions(sourceWidth: built.width, sourceHeight: built.height)
        let targetFPS = request.frameRate.resolvedFPS(sourceFPS: built.nominalFPS)
        let minFrameIntervalSec: Double? = targetFPS < (built.nominalFPS - 0.5) ? (0.85 / targetFPS) : nil
        let (rangeStartSec, rangeDurationSec) = try resolvedTimeRange(
            for: request,
            totalDuration: built.totalDurationSeconds
        )
        let timescale: CMTimeScale = 600
        let rangeStartCM = CMTime(seconds: rangeStartSec, preferredTimescale: timescale)
        let rangeDurationCM = CMTime(seconds: rangeDurationSec, preferredTimescale: timescale)

        let fm = FileManager.default
        if fm.fileExists(atPath: request.outputURL.path) {
            try fm.removeItem(at: request.outputURL)
        }

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: built.composition)
        } catch {
            throw VideoExportError.readerFailed(error.localizedDescription)
        }
        reader.timeRange = CMTimeRange(start: rangeStartCM, duration: rangeDurationCM)

        let videoReaderSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: VideoPlayerController.preferredPixelFormats(for: request.segments.first?.metadata),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        let videoOutput = AVAssetReaderTrackOutput(track: built.videoTrack, outputSettings: videoReaderSettings)
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else {
            throw VideoExportError.readerFailed("Cannot attach video track output.")
        }
        reader.add(videoOutput)

        var audioOutput: AVAssetReaderTrackOutput?
        if let audioTrack = built.audioTrack {
            let audioReadSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: Self.audioSampleRate,
                AVNumberOfChannelsKey: Self.audioChannelCount,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ]
            let aOut = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: audioReadSettings)
            aOut.alwaysCopiesSampleData = false
            if reader.canAdd(aOut) {
                reader.add(aOut)
                audioOutput = aOut
            }
        }

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: request.outputURL, fileType: request.preset.fileType)
        } catch {
            throw VideoExportError.writerFailed(error.localizedDescription)
        }

        let colorProps = Self.colorProperties(for: request.outputColorSpace)
        let videoWriteSettings = Self.videoWriterSettings(
            preset: request.preset,
            width: targetDims.width,
            height: targetDims.height,
            fps: targetFPS,
            colorProperties: colorProps
        )
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoWriteSettings)
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else {
            throw VideoExportError.writerFailed("Cannot attach hardware video writer input.")
        }
        writer.add(videoInput)

        let adaptorAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_64RGBAHalf,
            kCVPixelBufferWidthKey as String: targetDims.width,
            kCVPixelBufferHeightKey as String: targetDims.height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: adaptorAttributes
        )

        var audioInput: AVAssetWriterInput?
        if audioOutput != nil {
            let audioWriteSettings = Self.audioWriterSettings(for: request.preset)
            let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: audioWriteSettings)
            aIn.expectsMediaDataInRealTime = false
            if writer.canAdd(aIn) {
                writer.add(aIn)
                audioInput = aIn
            }
        }

        var exportCache: CVMetalTextureCache?
        let cacheStatus = CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, renderer.device, nil, &exportCache)
        guard cacheStatus == kCVReturnSuccess, let exportCache else {
            throw VideoEngineError.textureCacheCreationFailed(cacheStatus)
        }

        guard writer.startWriting() else {
            throw VideoExportError.writerFailed(writer.error?.localizedDescription ?? "AVAssetWriter failed to start.")
        }
        writer.startSession(atSourceTime: .zero)

        guard reader.startReading() else {
            writer.cancelWriting()
            try? fm.removeItem(at: request.outputURL)
            throw VideoExportError.readerFailed(reader.error?.localizedDescription ?? "AVAssetReader failed to start.")
        }

        let cancelFlag = OSAllocatedUnfairLock<Bool>(initialState: false)
        let estimatedFrames = max(1, Int((rangeDurationSec * targetFPS).rounded()))
        let startTime = CFAbsoluteTimeGetCurrent()

        nonisolated(unsafe) let unsafeReader = reader
        nonisolated(unsafe) let unsafeVideoOutput = videoOutput
        nonisolated(unsafe) let unsafeAudioOutput = audioOutput
        nonisolated(unsafe) let unsafeWriter = writer
        nonisolated(unsafe) let unsafeVideoInput = videoInput
        nonisolated(unsafe) let unsafeAudioInput = audioInput
        nonisolated(unsafe) let unsafeAdaptor = adaptor
        nonisolated(unsafe) let unsafeCache = exportCache

        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    try await self.pumpVideoFrames(
                        reader: unsafeReader,
                        videoOutput: unsafeVideoOutput,
                        videoInput: unsafeVideoInput,
                        adaptor: unsafeAdaptor,
                        cache: unsafeCache,
                        spans: built.segmentSpans,
                        orientations: built.orientations,
                        rangeStartCM: rangeStartCM,
                        rangeDurationSec: rangeDurationSec,
                        minFrameIntervalSec: minFrameIntervalSec,
                        estimatedFrames: estimatedFrames,
                        startTime: startTime,
                        cancelFlag: cancelFlag,
                        onProgress: onProgress
                    )
                }

                if let unsafeAudioOutput, let unsafeAudioInput {
                    group.addTask {
                        try await self.pumpAudioSamples(
                            reader: unsafeReader,
                            audioOutput: unsafeAudioOutput,
                            audioInput: unsafeAudioInput,
                            rangeStartCM: rangeStartCM,
                            cancelFlag: cancelFlag
                        )
                    }
                }

                try await group.waitForAll()
            }

            if Task.isCancelled || cancelFlag.withLock({ $0 }) {
                reader.cancelReading()
                writer.cancelWriting()
                try? fm.removeItem(at: request.outputURL)
                CVMetalTextureCacheFlush(exportCache, 0)
                throw VideoExportError.cancelled
            }

            if reader.status == .failed {
                writer.cancelWriting()
                try? fm.removeItem(at: request.outputURL)
                CVMetalTextureCacheFlush(exportCache, 0)
                throw VideoExportError.readerFailed(reader.error?.localizedDescription ?? "Reader aborted.")
            }

            await writer.finishWriting()
            CVMetalTextureCacheFlush(exportCache, 0)

            if writer.status == .failed {
                try? fm.removeItem(at: request.outputURL)
                throw VideoExportError.writerFailed(writer.error?.localizedDescription ?? "Writer failed to finalize.")
            }

            onProgress(VideoExportProgress(
                fraction: 1.0,
                framesCompleted: estimatedFrames,
                estimatedFrames: estimatedFrames,
                elapsedSeconds: CFAbsoluteTimeGetCurrent() - startTime,
                estimatedRemainingSeconds: 0
            ))
            return request.outputURL
        } onCancel: {
            cancelFlag.withLock { $0 = true }
            unsafeReader.cancelReading()
            unsafeWriter.cancelWriting()
        }
    }

    // MARK: - Composition & Range Resolution

    private func buildComposition(from segments: [VideoExportSegment]) async throws -> BuiltComposition {
        let composition = AVMutableComposition()
        guard let v1 = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw VideoExportError.compositionFailed("Unable to create video composition track.")
        }

        let needsAudio = segments.contains { $0.hasAudio && !$0.isAudioMuted }
        let a1 = needsAudio
            ? composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            : nil

        var orientations: [UUID: VideoDisplayOrientation] = [:]
        var spans: [(segment: VideoExportSegment, start: Double, end: Double)] = []
        var cursor = CMTime.zero
        var outWidth = 1920
        var outHeight = 1080
        var nominalFPS = Self.defaultFrameRate
        var resolvedDimensions = false

        for segment in segments {
            try Task.checkCancellation()
            let asset = AVURLAsset(url: segment.url)
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            guard let srcVideo = videoTracks.first else { continue }

            let assetDuration = try await asset.load(.duration)
            let assetSeconds = (assetDuration.isValid && !assetDuration.isIndefinite && assetDuration.seconds.isFinite)
                ? max(0, assetDuration.seconds)
                : segment.trimEndSeconds
            let (naturalSize, preferredTransform, trackFPS) = try await srcVideo.load(
                .naturalSize,
                .preferredTransform,
                .nominalFrameRate
            )

            let orient = VideoDisplayOrientation(preferredTransform: preferredTransform)
            orientations[segment.clipID] = orient

            if !resolvedDimensions {
                let baseDims = orient.displayDimensions(
                    forWidth: max(2, Int(abs(naturalSize.width).rounded())),
                    height: max(2, Int(abs(naturalSize.height).rounded()))
                )
                let croppedDims = segment.crop.croppedDimensions(
                    sourceWidth: baseDims.width,
                    sourceHeight: baseDims.height
                )
                outWidth = croppedDims.width
                outHeight = croppedDims.height
                if trackFPS > 0 && trackFPS.isFinite {
                    nominalFPS = Double(trackFPS)
                }
                resolvedDimensions = true
            }

            let clampedStart = min(max(0, segment.trimStartSeconds), max(0, assetSeconds - TimelineClip.minimumDurationSeconds))
            let clampedEnd = min(
                max(clampedStart + TimelineClip.minimumDurationSeconds, segment.trimEndSeconds),
                max(clampedStart + TimelineClip.minimumDurationSeconds, assetSeconds)
            )
            let timescale: CMTimeScale = 600
            let startTime = CMTime(seconds: clampedStart, preferredTimescale: timescale)
            let rangeDuration = CMTime(seconds: clampedEnd - clampedStart, preferredTimescale: timescale)
            let timeRange = CMTimeRange(start: startTime, duration: rangeDuration)

            try v1.insertTimeRange(timeRange, of: srcVideo, at: cursor)

            if let a1, segment.hasAudio && !segment.isAudioMuted {
                let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
                if let srcAudio = audioTracks.first {
                    try? a1.insertTimeRange(timeRange, of: srcAudio, at: cursor)
                }
            }

            let segStart = cursor.seconds
            cursor = CMTimeAdd(cursor, rangeDuration)
            let segEnd = cursor.seconds
            spans.append((segment, segStart, segEnd))
        }

        let totalDuration = cursor.seconds.isFinite ? max(0, cursor.seconds) : 0
        guard totalDuration > 0, !spans.isEmpty else {
            throw VideoExportError.emptyTimeline
        }

        return BuiltComposition(
            composition: composition,
            videoTrack: v1,
            audioTrack: (a1?.segments.isEmpty == false) ? a1 : nil,
            orientations: orientations,
            segmentSpans: spans,
            width: outWidth,
            height: outHeight,
            nominalFPS: nominalFPS,
            totalDurationSeconds: totalDuration
        )
    }

    private func resolvedTimeRange(
        for request: VideoExportRequest,
        totalDuration: Double
    ) throws -> (start: Double, duration: Double) {
        switch request.exportRange {
        case .fullTimeline:
            return (0, totalDuration)
        case .inOutRange:
            let start = min(max(0, request.inPointSeconds ?? 0), totalDuration)
            let end = min(max(start, request.outPointSeconds ?? totalDuration), totalDuration)
            let duration = end - start
            guard duration >= TimelineClip.minimumDurationSeconds else {
                throw VideoExportError.invalidRange
            }
            return (start, duration)
        }
    }

    // MARK: - Sample Pumps (VideoToolbox Hardware Encoding)

    private func pumpVideoFrames(
        reader: AVAssetReader,
        videoOutput: AVAssetReaderTrackOutput,
        videoInput: AVAssetWriterInput,
        adaptor: AVAssetWriterInputPixelBufferAdaptor,
        cache: CVMetalTextureCache,
        spans: [(segment: VideoExportSegment, start: Double, end: Double)],
        orientations: [UUID: VideoDisplayOrientation],
        rangeStartCM: CMTime,
        rangeDurationSec: Double,
        minFrameIntervalSec: Double?,
        estimatedFrames: Int,
        startTime: CFAbsoluteTime,
        cancelFlag: OSAllocatedUnfairLock<Bool>,
        onProgress: @escaping @Sendable (VideoExportProgress) -> Void
    ) async throws {
        let queue = DispatchQueue(label: "com.moving.export.video", qos: .userInitiated)
        nonisolated(unsafe) let unsafeReader = reader
        nonisolated(unsafe) let unsafeOutput = videoOutput
        nonisolated(unsafe) let unsafeInput = videoInput
        nonisolated(unsafe) let unsafeAdaptor = adaptor
        nonisolated(unsafe) let unsafeCache = cache

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var frameCount = 0
            var lastAcceptedPTS: Double?
            var isCompleted = false

            unsafeInput.requestMediaDataWhenReady(on: queue) {
                while unsafeInput.isReadyForMoreMediaData {
                    if isCompleted { return }
                    if Task.isCancelled || cancelFlag.withLock({ $0 }) {
                        isCompleted = true
                        unsafeInput.markAsFinished()
                        continuation.resume(throwing: VideoExportError.cancelled)
                        return
                    }

                    guard unsafeReader.status == .reading,
                          let sampleBuffer = unsafeOutput.copyNextSampleBuffer() else {
                        isCompleted = true
                        unsafeInput.markAsFinished()
                        continuation.resume()
                        return
                    }

                    guard let inputPB = CMSampleBufferGetImageBuffer(sampleBuffer) else {
                        continue
                    }

                    let rawPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                    let ptsSec = rawPTS.seconds.isFinite ? rawPTS.seconds : 0
                    if let minInterval = minFrameIntervalSec,
                       let lastPTS = lastAcceptedPTS,
                       (ptsSec - lastPTS) < minInterval {
                        continue
                    }
                    lastAcceptedPTS = ptsSec
                    let activeSpan = spans.first(where: { ptsSec >= $0.start && ptsSec < $0.end }) ?? spans.last
                    guard let activeSpan else { continue }

                    guard let pool = unsafeAdaptor.pixelBufferPool else {
                        isCompleted = true
                        unsafeInput.markAsFinished()
                        continuation.resume(throwing: VideoExportError.pixelBufferPoolUnavailable)
                        return
                    }

                    var outputPB: CVPixelBuffer?
                    let poolStatus = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &outputPB)
                    guard poolStatus == kCVReturnSuccess, let outputPB else {
                        isCompleted = true
                        unsafeInput.markAsFinished()
                        continuation.resume(throwing: VideoExportError.pixelBufferPoolUnavailable)
                        return
                    }

                    let orient = orientations[activeSpan.segment.clipID] ?? .upright
                    do {
                        try self.renderer.renderPixelBuffer(
                            inputPB,
                            into: outputPB,
                            grade: activeSpan.segment.grade,
                            crop: activeSpan.segment.crop,
                            orientation: orient,
                            lutURL: activeSpan.segment.lutURL,
                            textureCache: unsafeCache
                        )
                    } catch {
                        isCompleted = true
                        unsafeInput.markAsFinished()
                        continuation.resume(throwing: error)
                        return
                    }

                    let adjustedPTS = CMTimeSubtract(rawPTS, rangeStartCM)
                    let presentationPTS = adjustedPTS >= .zero ? adjustedPTS : .zero
                    if !unsafeAdaptor.append(outputPB, withPresentationTime: presentationPTS) {
                        isCompleted = true
                        unsafeInput.markAsFinished()
                        continuation.resume(throwing: VideoExportError.writerFailed("Failed to append encoded video frame."))
                        return
                    }

                    frameCount += 1
                    if frameCount % Self.cacheFlushIntervalFrames == 0 {
                        CVMetalTextureCacheFlush(unsafeCache, 0)
                    }

                    let relSeconds = max(0, ptsSec - rangeStartCM.seconds)
                    let fraction = rangeDurationSec > 0 ? min(0.995, relSeconds / rangeDurationSec) : 0
                    let elapsed = CFAbsoluteTimeGetCurrent() - startTime
                    let eta: Double? = (fraction > 0.02 && elapsed > 0.2)
                        ? max(0, elapsed * (1.0 - fraction) / fraction)
                        : nil

                    onProgress(VideoExportProgress(
                        fraction: fraction,
                        framesCompleted: frameCount,
                        estimatedFrames: max(estimatedFrames, frameCount),
                        elapsedSeconds: elapsed,
                        estimatedRemainingSeconds: eta
                    ))
                }
            }
        }
    }

    private func pumpAudioSamples(
        reader: AVAssetReader,
        audioOutput: AVAssetReaderTrackOutput,
        audioInput: AVAssetWriterInput,
        rangeStartCM: CMTime,
        cancelFlag: OSAllocatedUnfairLock<Bool>
    ) async throws {
        let queue = DispatchQueue(label: "com.moving.export.audio", qos: .userInitiated)
        nonisolated(unsafe) let unsafeReader = reader
        nonisolated(unsafe) let unsafeOutput = audioOutput
        nonisolated(unsafe) let unsafeInput = audioInput

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var isCompleted = false

            unsafeInput.requestMediaDataWhenReady(on: queue) {
                while unsafeInput.isReadyForMoreMediaData {
                    if isCompleted { return }
                    if Task.isCancelled || cancelFlag.withLock({ $0 }) {
                        isCompleted = true
                        unsafeInput.markAsFinished()
                        continuation.resume(throwing: VideoExportError.cancelled)
                        return
                    }

                    guard unsafeReader.status == .reading,
                          let sampleBuffer = unsafeOutput.copyNextSampleBuffer() else {
                        isCompleted = true
                        unsafeInput.markAsFinished()
                        continuation.resume()
                        return
                    }

                    let bufferToAppend: CMSampleBuffer
                    if rangeStartCM > .zero, let shifted = Self.shiftSampleTiming(sampleBuffer, offset: rangeStartCM) {
                        bufferToAppend = shifted
                    } else {
                        bufferToAppend = sampleBuffer
                    }

                    if !unsafeInput.append(bufferToAppend) {
                        isCompleted = true
                        unsafeInput.markAsFinished()
                        continuation.resume(throwing: VideoExportError.writerFailed("Failed to append audio sample."))
                        return
                    }
                }
            }
        }
    }

    private static func shiftSampleTiming(_ sample: CMSampleBuffer, offset: CMTime) -> CMSampleBuffer? {
        var count: CMItemCount = 0
        guard CMSampleBufferGetSampleTimingInfoArray(sample, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count) == noErr,
              count > 0 else {
            return nil
        }
        var timings = Array(
            repeating: CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .invalid, decodeTimeStamp: .invalid),
            count: count
        )
        guard CMSampleBufferGetSampleTimingInfoArray(sample, entryCount: count, arrayToFill: &timings, entriesNeededOut: nil) == noErr else {
            return nil
        }
        for idx in timings.indices {
            if timings[idx].presentationTimeStamp.isValid {
                let shifted = CMTimeSubtract(timings[idx].presentationTimeStamp, offset)
                timings[idx].presentationTimeStamp = shifted >= .zero ? shifted : .zero
            }
            if timings[idx].decodeTimeStamp.isValid {
                let shifted = CMTimeSubtract(timings[idx].decodeTimeStamp, offset)
                timings[idx].decodeTimeStamp = shifted >= .zero ? shifted : .zero
            }
        }
        var copy: CMSampleBuffer?
        guard CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sample,
            sampleTimingEntryCount: count,
            sampleTimingArray: &timings,
            sampleBufferOut: &copy
        ) == noErr else {
            return nil
        }
        return copy
    }

    // MARK: - Writer Color & Codec Settings

    private static func colorProperties(for space: VideoOutputColorSpace) -> [String: Any] {
        switch space {
        case .rec709:
            return [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ]
        case .displayP3:
            return [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_P3_D65,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ]
        }
    }

    private static func videoWriterSettings(
        preset: VideoExportPreset,
        width: Int,
        height: Int,
        fps: Double,
        colorProperties: [String: Any]
    ) -> [String: Any] {
        switch preset {
        case .hevc10Bit:
            let rawBitRate = Int(Double(width * height) * max(24.0, fps) * bitsPerPixelFrameFactor)
            let bitRate = max(minBitRate, min(maxBitRate, rawBitRate))
            let compression: [String: Any] = [
                kVTCompressionPropertyKey_ProfileLevel as String: kVTProfileLevel_HEVC_Main10_AutoLevel,
                kVTCompressionPropertyKey_RealTime as String: false,
                kVTCompressionPropertyKey_ExpectedFrameRate as String: fps,
                kVTCompressionPropertyKey_AverageBitRate as String: bitRate,
                kVTCompressionPropertyKey_AllowFrameReordering as String: true,
            ]
            return [
                AVVideoCodecKey: AVVideoCodecType.hevc,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoColorPropertiesKey: colorProperties,
                AVVideoCompressionPropertiesKey: compression,
            ]

        case .proRes422:
            return [
                AVVideoCodecKey: AVVideoCodecType.proRes422,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoColorPropertiesKey: colorProperties,
            ]
        }
    }

    private static func audioWriterSettings(for preset: VideoExportPreset) -> [String: Any] {
        switch preset {
        case .hevc10Bit:
            return [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: audioSampleRate,
                AVNumberOfChannelsKey: audioChannelCount,
                AVEncoderBitRateKey: hevcAACBitRate,
            ]
        case .proRes422:
            return [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: audioSampleRate,
                AVNumberOfChannelsKey: audioChannelCount,
                AVLinearPCMBitDepthKey: 24,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ]
        }
    }
}
