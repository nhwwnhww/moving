import Foundation

public enum ChromaSubsampling: String, Codable, CaseIterable, Sendable {
    case yuv420 = "4:2:0"
    case yuv422 = "4:2:2"
    case yuv444 = "4:4:4"
}

/// Log-profile detection result. Canon does not tag C-Log3 in the HEVC VUI, so detection is a
/// heuristic (`probable`) until the user confirms it by choosing an input space.
public enum LogProfileHint: String, Codable, CaseIterable, Sendable {
    case none
    case canonLog3Probable
    case canonLog3Confirmed

    public var badgeText: String? {
        switch self {
        case .none: nil
        case .canonLog3Probable: "C-Log3?"
        case .canonLog3Confirmed: "C-Log3"
        }
    }
}

/// Codable mirror of `CMTime` (value / timescale) so EditEngine stays CoreMedia-free.
public struct VideoTimecode: Codable, Equatable, Hashable, Sendable {
    public var value: Int64
    public var timescale: Int32

    public init(value: Int64, timescale: Int32) {
        self.value = value
        self.timescale = timescale
    }

    public var seconds: Double {
        timescale > 0 ? Double(value) / Double(timescale) : 0
    }
}

/// Clip In/Out marks. `nil` means clip start / clip end respectively.
public struct VideoClipRange: Codable, Equatable, Sendable {
    public var inPoint: VideoTimecode?
    public var outPoint: VideoTimecode?

    public static let full = VideoClipRange()

    public init(inPoint: VideoTimecode? = nil, outPoint: VideoTimecode? = nil) {
        self.inPoint = inPoint
        self.outPoint = outPoint
    }
}

public struct VideoAssetMetadata: Codable, Equatable, Sendable {
    public var durationSeconds: Double
    public var nominalFrameRate: Double
    public var minFrameDuration: VideoTimecode?
    public var pixelWidth: Int
    public var pixelHeight: Int
    /// Four-character media subtype, e.g. `hvc1`, `avc1`, `apch`.
    public var codecFourCC: String
    /// Human-readable codec, e.g. `HEVC`, `H.264`, `ProRes 422 HQ`.
    public var codecDisplayName: String
    public var bitDepth: Int?
    public var chromaSubsampling: ChromaSubsampling?
    public var isFullRange: Bool?
    /// Raw `kCMFormatDescriptionExtension_*` strings (e.g. `ITU_R_709_2`), `nil` when untagged.
    public var colorPrimaries: String?
    public var transferFunction: String?
    public var ycbcrMatrix: String?
    public var cameraMake: String?
    public var cameraModel: String?
    public var captureDate: Date?
    public var hasAudio: Bool
    public var fileSizeBytes: Int64?
    public var logProfileHint: LogProfileHint

    public init(
        durationSeconds: Double,
        nominalFrameRate: Double,
        minFrameDuration: VideoTimecode? = nil,
        pixelWidth: Int,
        pixelHeight: Int,
        codecFourCC: String,
        codecDisplayName: String,
        bitDepth: Int? = nil,
        chromaSubsampling: ChromaSubsampling? = nil,
        isFullRange: Bool? = nil,
        colorPrimaries: String? = nil,
        transferFunction: String? = nil,
        ycbcrMatrix: String? = nil,
        cameraMake: String? = nil,
        cameraModel: String? = nil,
        captureDate: Date? = nil,
        hasAudio: Bool = false,
        fileSizeBytes: Int64? = nil,
        logProfileHint: LogProfileHint = .none
    ) {
        self.durationSeconds = durationSeconds
        self.nominalFrameRate = nominalFrameRate
        self.minFrameDuration = minFrameDuration
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.codecFourCC = codecFourCC
        self.codecDisplayName = codecDisplayName
        self.bitDepth = bitDepth
        self.chromaSubsampling = chromaSubsampling
        self.isFullRange = isFullRange
        self.colorPrimaries = colorPrimaries
        self.transferFunction = transferFunction
        self.ycbcrMatrix = ycbcrMatrix
        self.cameraMake = cameraMake
        self.cameraModel = cameraModel
        self.captureDate = captureDate
        self.hasAudio = hasAudio
        self.fileSizeBytes = fileSizeBytes
        self.logProfileHint = logProfileHint
    }
}

/// Path-only catalog entry for a video clip. Original media is never copied or modified.
public struct CatalogVideoRecord: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var originalPath: String
    public var bookmarkData: Data?
    public var filename: String
    public var importedAt: Date
    public var metadata: VideoAssetMetadata?
    public var rating: Int
    public var flag: PickFlag
    public var grade: VideoGradeSettings
    public var range: VideoClipRange

    public init(
        id: UUID = UUID(),
        originalPath: String,
        bookmarkData: Data? = nil,
        filename: String,
        importedAt: Date = Date(),
        metadata: VideoAssetMetadata? = nil,
        rating: Int = 0,
        flag: PickFlag = .none,
        grade: VideoGradeSettings = .default,
        range: VideoClipRange = .full
    ) {
        self.id = id
        self.originalPath = originalPath
        self.bookmarkData = bookmarkData
        self.filename = filename
        self.importedAt = importedAt
        self.metadata = metadata
        self.rating = rating
        self.flag = flag
        self.grade = grade
        self.range = range
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.originalPath = try container.decode(String.self, forKey: .originalPath)
        self.bookmarkData = try container.decodeIfPresent(Data.self, forKey: .bookmarkData)
        self.filename = try container.decode(String.self, forKey: .filename)
        self.importedAt = try container.decode(Date.self, forKey: .importedAt)
        self.metadata = try container.decodeIfPresent(VideoAssetMetadata.self, forKey: .metadata)
        self.rating = try container.decodeIfPresent(Int.self, forKey: .rating) ?? 0
        self.flag = try container.decodeIfPresent(PickFlag.self, forKey: .flag) ?? .none
        self.grade = try container.decodeIfPresent(VideoGradeSettings.self, forKey: .grade) ?? .default
        self.range = try container.decodeIfPresent(VideoClipRange.self, forKey: .range) ?? .full
    }
}

/// Secondary sub-module tabs inside Video Mode `Develop`.
public enum VideoDevelopTab: String, Codable, CaseIterable, Identifiable, Sendable {
    case edit
    case color
    case export

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .edit: "Edit"
        case .color: "Color"
        case .export: "Export"
        }
    }
}

public enum TimelineTrackKind: String, Codable, Sendable {
    case video
    case audio
}

/// A placed segment on the PR-style timeline referencing a cataloged `CatalogVideoRecord`,
/// with its own source trim bounds and independent `VideoGradeSettings`.
public struct TimelineClip: Codable, Identifiable, Equatable, Sendable {
    public static let minimumDurationSeconds: Double = 0.05

    public var id: UUID
    public var sourceVideoID: UUID
    public var timelineStartSeconds: Double
    public var trimStartSeconds: Double
    public var trimEndSeconds: Double
    public var grade: VideoGradeSettings
    public var crop: VideoCropSettings
    public var hasAudio: Bool

    public var durationSeconds: Double {
        max(Self.minimumDurationSeconds, trimEndSeconds - trimStartSeconds)
    }

    public var timelineEndSeconds: Double {
        timelineStartSeconds + durationSeconds
    }

    public init(
        id: UUID = UUID(),
        sourceVideoID: UUID,
        timelineStartSeconds: Double = 0,
        trimStartSeconds: Double = 0,
        trimEndSeconds: Double,
        grade: VideoGradeSettings = .default,
        crop: VideoCropSettings = .full,
        hasAudio: Bool = true
    ) {
        let safeStart = (trimStartSeconds.isFinite && trimStartSeconds >= 0) ? trimStartSeconds : 0
        let safeEnd = trimEndSeconds.isFinite
            ? max(safeStart + Self.minimumDurationSeconds, trimEndSeconds)
            : (safeStart + Self.minimumDurationSeconds)
        self.id = id
        self.sourceVideoID = sourceVideoID
        self.timelineStartSeconds = (timelineStartSeconds.isFinite && timelineStartSeconds >= 0) ? timelineStartSeconds : 0
        self.trimStartSeconds = safeStart
        self.trimEndSeconds = safeEnd
        self.grade = grade
        self.crop = crop
        self.hasAudio = hasAudio
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.sourceVideoID = try container.decode(UUID.self, forKey: .sourceVideoID)
        let tlStart = try container.decodeIfPresent(Double.self, forKey: .timelineStartSeconds) ?? 0
        let trStart = try container.decodeIfPresent(Double.self, forKey: .trimStartSeconds) ?? 0
        let trEnd = try container.decodeIfPresent(Double.self, forKey: .trimEndSeconds) ?? (trStart + 5.0)
        self.timelineStartSeconds = (tlStart.isFinite && tlStart >= 0) ? tlStart : 0
        self.trimStartSeconds = (trStart.isFinite && trStart >= 0) ? trStart : 0
        self.trimEndSeconds = trEnd.isFinite ? max(self.trimStartSeconds + Self.minimumDurationSeconds, trEnd) : (self.trimStartSeconds + Self.minimumDurationSeconds)
        self.grade = try container.decodeIfPresent(VideoGradeSettings.self, forKey: .grade) ?? .default
        self.crop = try container.decodeIfPresent(VideoCropSettings.self, forKey: .crop) ?? .full
        self.hasAudio = try container.decodeIfPresent(Bool.self, forKey: .hasAudio) ?? true
    }
}

public struct TimelineTrack: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: TimelineTrackKind
    public var isMuted: Bool
    public var isLocked: Bool
    public var clips: [TimelineClip]

    public init(
        id: UUID = UUID(),
        name: String,
        kind: TimelineTrackKind,
        isMuted: Bool = false,
        isLocked: Bool = false,
        clips: [TimelineClip] = []
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.isMuted = isMuted
        self.isLocked = isLocked
        self.clips = clips
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.name = try container.decodeIfPresent(String.self, forKey: .name) ?? "V1"
        self.kind = try container.decodeIfPresent(TimelineTrackKind.self, forKey: .kind) ?? .video
        self.isMuted = try container.decodeIfPresent(Bool.self, forKey: .isMuted) ?? false
        self.isLocked = try container.decodeIfPresent(Bool.self, forKey: .isLocked) ?? false
        self.clips = try container.decodeIfPresent([TimelineClip].self, forKey: .clips) ?? []
    }
}

/// PR-style V1 / A1 dual-track sequence persisted inside `CatalogDocument`.
public struct VideoTimelineSequence: Codable, Equatable, Sendable {
    public var tracks: [TimelineTrack]

    public init(tracks: [TimelineTrack] = VideoTimelineSequence.defaultTracks()) {
        self.tracks = tracks.isEmpty ? Self.defaultTracks() : tracks
        ensureDefaultTracks()
        recomputeOffsets()
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decoded = try container.decodeIfPresent([TimelineTrack].self, forKey: .tracks) ?? []
        self.tracks = decoded.isEmpty ? Self.defaultTracks() : decoded
        ensureDefaultTracks()
        recomputeOffsets()
    }

    public static func defaultTracks() -> [TimelineTrack] {
        [
            TimelineTrack(name: "V1", kind: .video),
            TimelineTrack(name: "A1", kind: .audio),
        ]
    }

    public var v1Clips: [TimelineClip] {
        get {
            tracks.first(where: { $0.kind == .video })?.clips ?? []
        }
        set {
            ensureDefaultTracks()
            if let idx = tracks.firstIndex(where: { $0.kind == .video }) {
                tracks[idx].clips = newValue
                recomputeOffsets()
            }
        }
    }

    public var isAudioTrackMuted: Bool {
        get {
            tracks.first(where: { $0.kind == .audio })?.isMuted ?? false
        }
        set {
            ensureDefaultTracks()
            if let idx = tracks.firstIndex(where: { $0.kind == .audio }) {
                tracks[idx].isMuted = newValue
            }
        }
    }

    public var totalDurationSeconds: Double {
        v1Clips.last?.timelineEndSeconds ?? 0
    }

    public mutating func recomputeOffsets() {
        guard let idx = tracks.firstIndex(where: { $0.kind == .video }) else { return }
        var cursor: Double = 0
        for i in tracks[idx].clips.indices {
            tracks[idx].clips[i].timelineStartSeconds = cursor
            cursor += tracks[idx].clips[i].durationSeconds
        }
    }

    public func clip(at seconds: Double) -> TimelineClip? {
        let clips = v1Clips
        guard !clips.isEmpty else { return nil }
        let safeSeconds = (seconds.isFinite && seconds >= 0) ? seconds : 0
        if let match = clips.first(where: { safeSeconds >= $0.timelineStartSeconds && safeSeconds < $0.timelineEndSeconds }) {
            return match
        }
        return clips.last
    }

    private mutating func ensureDefaultTracks() {
        if !tracks.contains(where: { $0.kind == .video }) {
            tracks.insert(TimelineTrack(name: "V1", kind: .video), at: 0)
        }
        if !tracks.contains(where: { $0.kind == .audio }) {
            tracks.append(TimelineTrack(name: "A1", kind: .audio))
        }
    }
}
