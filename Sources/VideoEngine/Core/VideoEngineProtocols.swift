import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import EditEngine
import Foundation
import Metal
import QuartzCore
import simd

// MARK: - Errors

public enum VideoEngineError: Error, LocalizedError, Sendable {
    case metalUnavailable
    case shaderCompilationFailed(String)
    case pipelineCreationFailed(String)
    case textureCacheCreationFailed(CVReturn)
    case unsupportedPixelFormat(OSType)
    case unreadableAsset(String)
    case missingVideoTrack

    public var errorDescription: String? {
        switch self {
        case .metalUnavailable:
            "Metal GPU device or command queue is unavailable."
        case .shaderCompilationFailed(let message):
            "Failed to compile Metal shader library: \(message)"
        case .pipelineCreationFailed(let message):
            "Failed to build Metal pipeline state: \(message)"
        case .textureCacheCreationFailed(let status):
            "Failed to create CVMetalTextureCache (status \(status))."
        case .unsupportedPixelFormat(let format):
            "Unsupported CVPixelBuffer pixel format: \(format)."
        case .unreadableAsset(let detail):
            "Unable to read video asset: \(detail)"
        case .missingVideoTrack:
            "Video asset contains no readable video track."
        }
    }
}

public enum CubeLUTError: Error, LocalizedError, Sendable, Equatable {
    case fileReadFailed(String)
    case missingLUT3DSize
    case unsupported1DLUT
    case invalidLUTSize(Int)
    case invalidDomain(String)
    case malformedLine(Int, String)
    case entryCountMismatch(expected: Int, actual: Int)
    case gpuUploadFailed

    public var errorDescription: String? {
        switch self {
        case .fileReadFailed(let message):
            "Failed to read .cube LUT file: \(message)"
        case .missingLUT3DSize:
            "Missing LUT_3D_SIZE header in .cube file."
        case .unsupported1DLUT:
            "1D .cube LUTs are not supported; please select a 3D .cube LUT."
        case .invalidLUTSize(let size):
            "Unsupported 3D LUT size \(size) (must be between 2 and 65)."
        case .invalidDomain(let detail):
            "Invalid LUT domain bounds: \(detail)"
        case .malformedLine(let line, let text):
            "Malformed .cube line \(line): \(text)"
        case .entryCountMismatch(let expected, let actual):
            "Expected \(expected) LUT entries, found \(actual)."
        case .gpuUploadFailed:
            "Failed to upload 3D LUT texture to Metal GPU."
        }
    }
}

// MARK: - Waveform Types

public enum WaveformDisplayMode: UInt32, CaseIterable, Identifiable, Sendable {
    case luma = 0
    case rgbOverlay = 1
    case rgbParade = 2

    public var id: UInt32 { rawValue }

    public var displayName: String {
        switch self {
        case .luma: "Luma"
        case .rgbOverlay: "RGB"
        case .rgbParade: "Parade"
        }
    }
}

public struct WaveformConfiguration: Equatable, Sendable {
    public static let defaultBinWidth: Int = 256
    public static let defaultBinHeight: Int = 256
    public static let defaultMaxSampleColumns: Int = 512
    public static let defaultMaxSampleRows: Int = 360
    public static let defaultTraceGain: Float = 24.0

    public var binWidth: Int
    public var binHeight: Int
    public var maxSampleColumns: Int
    public var maxSampleRows: Int
    public var traceGain: Float

    public init(
        binWidth: Int = WaveformConfiguration.defaultBinWidth,
        binHeight: Int = WaveformConfiguration.defaultBinHeight,
        maxSampleColumns: Int = WaveformConfiguration.defaultMaxSampleColumns,
        maxSampleRows: Int = WaveformConfiguration.defaultMaxSampleRows,
        traceGain: Float = WaveformConfiguration.defaultTraceGain
    ) {
        self.binWidth = binWidth
        self.binHeight = binHeight
        self.maxSampleColumns = maxSampleColumns
        self.maxSampleRows = maxSampleRows
        self.traceGain = traceGain
    }
}

// MARK: - Orientation

/// Normalized upright orientation derived from `AVAssetTrack.preferredTransform`.
/// Forward convention (source pixel space -> upright display space, top-left Y-down):
/// apply optional horizontal mirror first (`isMirrored`), then rotate clockwise by `quarterTurns * 90°`.
public struct VideoDisplayOrientation: Equatable, Hashable, Sendable {
    public let quarterTurns: Int
    public let isMirrored: Bool

    public static let upright = VideoDisplayOrientation(quarterTurns: 0, isMirrored: false)

    public var swapsAxes: Bool {
        quarterTurns % 2 == 1
    }

    public init(quarterTurns: Int, isMirrored: Bool = false) {
        self.quarterTurns = ((quarterTurns % 4) + 4) % 4
        self.isMirrored = isMirrored
    }

    public init(preferredTransform t: CGAffineTransform) {
        let det = Double(t.a * t.d - t.b * t.c)
        let mirrored = det < 0
        let ax = mirrored ? -Double(t.a) : Double(t.a)
        let ay = mirrored ? -Double(t.b) : Double(t.b)
        let angle = atan2(ay, ax)
        let turns = Int((angle / (.pi / 2.0)).rounded())
        self.init(quarterTurns: turns, isMirrored: mirrored)
    }

    public func displayDimensions(forWidth width: Int, height: Int) -> (width: Int, height: Int) {
        swapsAxes ? (height, width) : (width, height)
    }
}

// MARK: - GPU Uniform Layouts (Must match MSL definitions byte-for-byte)

/// Bitflags for `GradingUniforms.flags`.
public struct GradingFlags: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let inputIsRGBA         = GradingFlags(rawValue: 1 << 0)
    public static let bypassCST           = GradingFlags(rawValue: 1 << 1)
    public static let inputIsCanonLog3    = GradingFlags(rawValue: 1 << 2)
    public static let outputIsDisplayP3   = GradingFlags(rawValue: 1 << 3)
    public static let applySoftRollOff    = GradingFlags(rawValue: 1 << 4)
    public static let hasLUT              = GradingFlags(rawValue: 1 << 5)
    public static let lutAtCameraInput    = GradingFlags(rawValue: 1 << 6)
    public static let lutTetrahedral      = GradingFlags(rawValue: 1 << 7)
    public static let hasPrimaryGrade     = GradingFlags(rawValue: 1 << 8)
}

/// GPU uniform buffer passed to the video grading compute/fragment pass.
/// Stride is strictly 16-byte aligned (256 bytes) to match MSL layout.
public struct GradingUniforms: Sendable {
    public var ycbcrToRGB: simd_float3x3
    public var gamutMatrix: simd_float3x3
    /// (codeScale, lumaOffset, lumaRange, chromaOffset)
    public var ycbcrParams0: SIMD4<Float>
    /// (chromaRange, legalToCodeScale, legalToCodeOffset, lutIntensity)
    public var ycbcrParams1: SIMD4<Float>
    /// (domainMin.r, domainMin.g, domainMin.b, lutDimension)
    public var lutDomainMinAndSize: SIMD4<Float>
    /// (domainMax.r, domainMax.g, domainMax.b, unused)
    public var lutDomainMax: SIMD4<Float>
    public var flags: UInt32
    /// Clockwise 90-degree rotation turns (`0...3`) from `AVAssetTrack.preferredTransform`.
    public var rotationQuarterTurns: UInt32
    /// `1` if source requires horizontal flip prior to clockwise rotation, else `0`.
    public var isMirrored: UInt32
    public var pad0: UInt32
    /// (exposureEV, contrastNorm, highlightsNorm, shadowsNorm)
    public var primaryBasic0: SIMD4<Float>
    /// (tempNorm, tintNorm, saturationScale, unused)
    public var primaryBasic1: SIMD4<Float>
    /// (lift.red, lift.green, lift.blue, lift.master)
    public var primaryLift: SIMD4<Float>
    /// (gamma.red, gamma.green, gamma.blue, gamma.master)
    public var primaryGamma: SIMD4<Float>
    /// (gain.red, gain.green, gain.blue, gain.master)
    public var primaryGain: SIMD4<Float>
    /// Normalized upright crop rect: (minX, minY, width, height)
    public var cropRect: SIMD4<Float>

    public init(
        ycbcrToRGB: simd_float3x3 = matrix_identity_float3x3,
        gamutMatrix: simd_float3x3 = matrix_identity_float3x3,
        ycbcrParams0: SIMD4<Float> = .zero,
        ycbcrParams1: SIMD4<Float> = .zero,
        lutDomainMinAndSize: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 0),
        lutDomainMax: SIMD4<Float> = SIMD4<Float>(1, 1, 1, 0),
        flags: UInt32 = 0,
        rotationQuarterTurns: UInt32 = 0,
        isMirrored: UInt32 = 0,
        primaryBasic0: SIMD4<Float> = .zero,
        primaryBasic1: SIMD4<Float> = SIMD4<Float>(0, 0, 1, 0),
        primaryLift: SIMD4<Float> = .zero,
        primaryGamma: SIMD4<Float> = .zero,
        primaryGain: SIMD4<Float> = .zero,
        cropRect: SIMD4<Float> = SIMD4<Float>(0, 0, 1, 1)
    ) {
        self.ycbcrToRGB = ycbcrToRGB
        self.gamutMatrix = gamutMatrix
        self.ycbcrParams0 = ycbcrParams0
        self.ycbcrParams1 = ycbcrParams1
        self.lutDomainMinAndSize = lutDomainMinAndSize
        self.lutDomainMax = lutDomainMax
        self.flags = flags
        self.rotationQuarterTurns = rotationQuarterTurns
        self.isMirrored = isMirrored
        self.pad0 = 0
        self.primaryBasic0 = primaryBasic0
        self.primaryBasic1 = primaryBasic1
        self.primaryLift = primaryLift
        self.primaryGamma = primaryGamma
        self.primaryGain = primaryGain
        self.cropRect = cropRect
    }
}

public struct ViewportDisplayUniforms: Sendable {
    /// (scaleX, scaleY, offsetX, offsetY) in normalized clip space for aspect-ratio-preserving fit.
    public var rectTransform: SIMD4<Float>
    /// (r, g, b, a) background clear/letterbox color.
    public var backgroundColor: SIMD4<Float>

    public init(
        rectTransform: SIMD4<Float> = SIMD4<Float>(1, 1, 0, 0),
        backgroundColor: SIMD4<Float> = SIMD4<Float>(0.08, 0.08, 0.08, 1.0)
    ) {
        self.rectTransform = rectTransform
        self.backgroundColor = backgroundColor
    }
}

public struct WaveformAccumulateUniforms: Sendable {
    public var binWidth: UInt32
    public var binHeight: UInt32
    /// Exact integer columns sampled per output bin column (`texW >= binWidth * 2 ? 2 : 1`) to eliminate moiré banding.
    public var samplesPerBinX: UInt32
    public var strideY: UInt32
    /// (kr, kg, kb, 0) luminance weights matching active `VideoOutputColorSpace`.
    public var lumaWeights: SIMD4<Float>

    public init(
        binWidth: UInt32,
        binHeight: UInt32,
        samplesPerBinX: UInt32,
        strideY: UInt32,
        lumaWeights: SIMD4<Float>
    ) {
        self.binWidth = binWidth
        self.binHeight = binHeight
        self.samplesPerBinX = samplesPerBinX
        self.strideY = strideY
        self.lumaWeights = lumaWeights
    }
}

public struct WaveformDisplayUniforms: Sendable {
    public var binWidth: UInt32
    public var binHeight: UInt32
    public var mode: UInt32
    public var pad0: UInt32
    public var samplesPerColumn: Float
    public var traceGain: Float
    public var viewportWidth: Float
    public var viewportHeight: Float

    public init(
        binWidth: UInt32,
        binHeight: UInt32,
        mode: UInt32,
        samplesPerColumn: Float,
        traceGain: Float,
        viewportWidth: Float,
        viewportHeight: Float
    ) {
        self.binWidth = binWidth
        self.binHeight = binHeight
        self.mode = mode
        self.pad0 = 0
        self.samplesPerColumn = samplesPerColumn
        self.traceGain = traceGain
        self.viewportWidth = viewportWidth
        self.viewportHeight = viewportHeight
    }
}

// MARK: - LUT Data Model

public struct CubeLUTData: Sendable, Equatable {
    public let title: String?
    public let dimension: Int
    public let domainMin: SIMD3<Float>
    public let domainMax: SIMD3<Float>
    /// Flat RGB triplets of length `dimension * dimension * dimension`, R fastest, then G, then B.
    public let entries: [SIMD3<Float>]

    public init(
        title: String?,
        dimension: Int,
        domainMin: SIMD3<Float>,
        domainMax: SIMD3<Float>,
        entries: [SIMD3<Float>]
    ) {
        self.title = title
        self.dimension = dimension
        self.domainMin = domainMin
        self.domainMax = domainMax
        self.entries = entries
    }
}

// MARK: - Playback & Transport Models

public struct PlaybackCapabilities: Equatable, Sendable {
    public var canPlayFastForward: Bool
    public var canPlayReverse: Bool
    public var canPlayFastReverse: Bool
    public var canPlaySlowReverse: Bool

    public static let allSupported = PlaybackCapabilities(
        canPlayFastForward: true,
        canPlayReverse: true,
        canPlayFastReverse: true,
        canPlaySlowReverse: true
    )

    public static let forwardOnly = PlaybackCapabilities(
        canPlayFastForward: true,
        canPlayReverse: false,
        canPlayFastReverse: false,
        canPlaySlowReverse: false
    )

    public init(
        canPlayFastForward: Bool,
        canPlayReverse: Bool,
        canPlayFastReverse: Bool,
        canPlaySlowReverse: Bool
    ) {
        self.canPlayFastForward = canPlayFastForward
        self.canPlayReverse = canPlayReverse
        self.canPlayFastReverse = canPlayFastReverse
        self.canPlaySlowReverse = canPlaySlowReverse
    }
}

public enum TransportCommand: Equatable, Sendable {
    case togglePlayPause
    case shuttleReverse
    case pause
    case shuttleForward
    case stepFrame(Int)
    case markIn
    case markOut
    case clearInOut
    case toggleLoop
}

public enum TransportAction: Equatable, Sendable {
    case setRate(Float)
    case seekAndSetRate(seconds: Double, rate: Float)
    /// Used when reverse shuttle is requested on a Long-GOP stream reporting `canPlayReverse == false`.
    case steppedReverse(speed: Float)
    case stepFrames(Int)
    case updateRange(VideoClipRange)
    case setLoopEnabled(Bool)
    case none
}

// MARK: - Cross-Layer Protocols

/// Contract implemented by `VideoMetalRenderer` (`hydrogen-1`) and consumed by
/// `VideoPlayerController` (`hydrogen-2`) and UI views (`hydrogen-3` / `hydrogen-4`).
public protocol VideoFrameRendering: AnyObject, Sendable {
    func attachMainLayer(_ layer: CAMetalLayer?, drawableSize: CGSize)
    func attachWaveformLayer(_ layer: CAMetalLayer?, drawableSize: CGSize)
    func updateMainDrawableSize(_ size: CGSize)
    func updateWaveformDrawableSize(_ size: CGSize)
    func updateVideoOrientation(_ orientation: VideoDisplayOrientation)
    func updateGrade(_ grade: VideoGradeSettings, lutURL: URL?)
    func updateWaveformMode(_ mode: WaveformDisplayMode, isVisible: Bool)
    func updateBackgroundGray(_ gray: Float)
    func submitPixelBuffer(_ pixelBuffer: CVPixelBuffer, presentationTime: CMTime)
    func renderCurrentFrame()
    func clearFrameAndFlushCache()
}

/// Contract implemented by `VideoMetadataExtractor` (`hydrogen-2`).
public protocol VideoMetadataExtracting: Sendable {
    func extractMetadata(from url: URL) async throws -> VideoAssetMetadata
    func extractPosterThumbnail(from url: URL, maxPixelSize: Int) async -> CGImage?
}

/// Contract implemented by `VideoHoverScrubService` (`hydrogen-2`).
public protocol VideoHoverScrubbing: Actor {
    func scrubFrame(
        for videoID: UUID,
        url: URL,
        durationSeconds: Double,
        normalizedPosition: Double
    ) async -> CGImage?
    func cancelScrub(for videoID: UUID)
    func invalidate(videoID: UUID)
    func clearAll()
}
