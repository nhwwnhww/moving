import AVFoundation
import CoreGraphics
import CoreMedia
import EditEngine
import Foundation

/// Probes video tracks via `AVURLAsset` to extract codec, FPS, resolution, bit-depth,
/// chroma subsampling, color tags, camera metadata, and Canon Log 3 detection hint.
public final class VideoMetadataExtractor: VideoMetadataExtracting, Sendable {
    public static let defaultPosterMaxPixelSize = 480
    public static let defaultPosterFraction = 0.1
    private static let minimumHVCCLength = 22
    private static let hvccChromaByteOffset = 16
    private static let hvccBitDepthByteOffset = 17
    private static let posterToleranceSeconds = 0.5
    private static let posterTimescale: Int32 = 600

    public init() {}

    public func extractMetadata(from url: URL) async throws -> VideoAssetMetadata {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw VideoEngineError.unreadableAsset("File does not exist at \(url.path).")
        }

        let asset = AVURLAsset(url: url)
        let isReadable = try await asset.load(.isReadable)
        guard isReadable else {
            throw VideoEngineError.unreadableAsset("AVFoundation cannot read \(url.lastPathComponent).")
        }

        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let videoTrack = videoTracks.first else {
            throw VideoEngineError.missingVideoTrack
        }

        let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        let hasAudio = !audioTracks.isEmpty

        let durationCM = try await asset.load(.duration)
        let durationSeconds = (durationCM.isValid && !durationCM.isIndefinite && durationCM.seconds.isFinite)
            ? max(0, durationCM.seconds)
            : 0

        let (naturalSize, preferredTransform, nominalFPS, minFrameDurCM, formatDescriptions) =
            try await videoTrack.load(
                .naturalSize,
                .preferredTransform,
                .nominalFrameRate,
                .minFrameDuration,
                .formatDescriptions
            )

        let displaySize = naturalSize.applying(preferredTransform)
        let pixelWidth = max(0, Int(abs(displaySize.width).rounded()))
        let pixelHeight = max(0, Int(abs(displaySize.height).rounded()))

        let nominalFrameRate: Double
        if nominalFPS > 0 && nominalFPS.isFinite {
            nominalFrameRate = Double(nominalFPS)
        } else if minFrameDurCM.isValid && !minFrameDurCM.isIndefinite && minFrameDurCM.seconds > 0 {
            nominalFrameRate = 1.0 / minFrameDurCM.seconds
        } else {
            nominalFrameRate = 0
        }

        let minFrameDuration: VideoTimecode?
        if minFrameDurCM.isValid && !minFrameDurCM.isIndefinite && minFrameDurCM.timescale > 0 && minFrameDurCM.value > 0 {
            minFrameDuration = VideoTimecode(value: minFrameDurCM.value, timescale: minFrameDurCM.timescale)
        } else {
            minFrameDuration = nil
        }

        let formatInfo = Self.extractFormatInfo(from: formatDescriptions.first)
        let metadataProbe = await Self.extractAllMetadata(from: asset, videoTrack: videoTrack)

        let fileSizeBytes: Int64?
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
            fileSizeBytes = Int64(size)
        } else {
            fileSizeBytes = nil
        }

        let logProfileHint = Self.detectLogProfileHint(
            filename: url.lastPathComponent,
            cameraMake: metadataProbe.cameraMake,
            cameraModel: metadataProbe.cameraModel,
            metadataStrings: metadataProbe.allStrings,
            bitDepth: formatInfo.bitDepth,
            chromaSubsampling: formatInfo.chromaSubsampling,
            transferFunction: formatInfo.transferFunction
        )

        return VideoAssetMetadata(
            durationSeconds: durationSeconds,
            nominalFrameRate: nominalFrameRate,
            minFrameDuration: minFrameDuration,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            codecFourCC: formatInfo.codecFourCC,
            codecDisplayName: formatInfo.codecDisplayName,
            bitDepth: formatInfo.bitDepth,
            chromaSubsampling: formatInfo.chromaSubsampling,
            isFullRange: formatInfo.isFullRange,
            colorPrimaries: formatInfo.colorPrimaries,
            transferFunction: formatInfo.transferFunction,
            ycbcrMatrix: formatInfo.ycbcrMatrix,
            cameraMake: metadataProbe.cameraMake,
            cameraModel: metadataProbe.cameraModel,
            captureDate: metadataProbe.captureDate,
            hasAudio: hasAudio,
            fileSizeBytes: fileSizeBytes,
            logProfileHint: logProfileHint
        )
    }

    public func extractPosterThumbnail(
        from url: URL,
        maxPixelSize: Int = VideoMetadataExtractor.defaultPosterMaxPixelSize
    ) async -> CGImage? {
        guard maxPixelSize > 0, FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        let asset = AVURLAsset(url: url)
        guard (try? await asset.load(.isReadable)) == true else {
            return nil
        }

        let durationSeconds = (try? await asset.load(.duration).seconds) ?? 0
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
        let tolerance = CMTime(
            seconds: Self.posterToleranceSeconds,
            preferredTimescale: Self.posterTimescale
        )
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        let targetSeconds = (durationSeconds.isFinite && durationSeconds > 0)
            ? durationSeconds * Self.defaultPosterFraction
            : 0
        let targetTime = CMTime(seconds: targetSeconds, preferredTimescale: Self.posterTimescale)

        if let result = try? await generator.image(at: targetTime) {
            return result.image
        }
        if targetSeconds > 0, let fallback = try? await generator.image(at: .zero) {
            return fallback.image
        }
        return nil
    }

    // MARK: - Format Description & ISO/IEC 14496-15 hvcC Parsing

    private struct FormatInfo {
        var codecFourCC: String = ""
        var codecDisplayName: String = "Unknown"
        var bitDepth: Int?
        var chromaSubsampling: ChromaSubsampling?
        var isFullRange: Bool?
        var colorPrimaries: String?
        var transferFunction: String?
        var ycbcrMatrix: String?
    }

    private static func extractFormatInfo(from description: CMFormatDescription?) -> FormatInfo {
        guard let description else { return FormatInfo() }

        let subType = CMFormatDescriptionGetMediaSubType(description)
        let fourCC = fourCCString(from: subType)
        let displayName = codecDisplayName(for: fourCC)

        let colorPrimaries = CMFormatDescriptionGetExtension(
            description,
            extensionKey: kCMFormatDescriptionExtension_ColorPrimaries
        ) as? String
        let transferFunction = CMFormatDescriptionGetExtension(
            description,
            extensionKey: kCMFormatDescriptionExtension_TransferFunction
        ) as? String
        let ycbcrMatrix = CMFormatDescriptionGetExtension(
            description,
            extensionKey: kCMFormatDescriptionExtension_YCbCrMatrix
        ) as? String

        let isFullRange: Bool?
        if let rawFullRange = CMFormatDescriptionGetExtension(
            description,
            extensionKey: kCMFormatDescriptionExtension_FullRangeVideo
        ) {
            if let boolVal = rawFullRange as? Bool {
                isFullRange = boolVal
            } else if let numVal = rawFullRange as? NSNumber {
                isFullRange = numVal.boolValue
            } else {
                isFullRange = nil
            }
        } else {
            isFullRange = nil
        }

        var bitDepth: Int?
        if let bitsVal = CMFormatDescriptionGetExtension(
            description,
            extensionKey: kCMFormatDescriptionExtension_BitsPerComponent
        ) as? NSNumber {
            let parsed = bitsVal.intValue
            if parsed > 0 { bitDepth = parsed }
        }

        var chromaSubsampling: ChromaSubsampling?
        if let atoms = CMFormatDescriptionGetExtension(
            description,
            extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms
        ) as? [String: Any],
           let hvccData = atoms["hvcC"] as? Data {
            let parsed = parseHVCCConfiguration(hvccData)
            if let hvccBitDepth = parsed.bitDepth {
                bitDepth = hvccBitDepth
            }
            if let hvccChroma = parsed.chromaSubsampling {
                chromaSubsampling = hvccChroma
            }
        }

        // ProRes FourCC fallback when container omits explicit extension atoms.
        let lowerFourCC = fourCC.lowercased()
        switch lowerFourCC {
        case "apch", "apcn", "apcs", "apco":
            bitDepth = bitDepth ?? 10
            chromaSubsampling = chromaSubsampling ?? .yuv422
        case "ap4h", "ap4x":
            bitDepth = bitDepth ?? 12
            chromaSubsampling = chromaSubsampling ?? .yuv444
        default:
            break
        }

        return FormatInfo(
            codecFourCC: fourCC,
            codecDisplayName: displayName,
            bitDepth: bitDepth,
            chromaSubsampling: chromaSubsampling,
            isFullRange: isFullRange,
            colorPrimaries: colorPrimaries,
            transferFunction: transferFunction,
            ycbcrMatrix: ycbcrMatrix
        )
    }

    /// Parses ISO/IEC 14496-15 `HEVCDecoderConfigurationRecord` (`hvcC`).
    /// - Byte 16 low 2 bits (`0x03`): `chromaFormat` (`1` = 4:2:0, `2` = 4:2:2, `3` = 4:4:4).
    /// - Byte 17 low 3 bits (`0x07`): `bitDepthLumaMinus8` (`8 + value`).
    public static func parseHVCCConfiguration(
        _ data: Data
    ) -> (bitDepth: Int?, chromaSubsampling: ChromaSubsampling?) {
        guard data.count >= minimumHVCCLength else {
            return (nil, nil)
        }
        let chromaByte = data[data.startIndex + hvccChromaByteOffset]
        let bitDepthByte = data[data.startIndex + hvccBitDepthByteOffset]

        let chromaCode = chromaByte & 0x03
        let chroma: ChromaSubsampling?
        switch chromaCode {
        case 1: chroma = .yuv420
        case 2: chroma = .yuv422
        case 3: chroma = .yuv444
        default: chroma = nil
        }

        let bitDepth = 8 + Int(bitDepthByte & 0x07)
        return (bitDepth, chroma)
    }

    public static func fourCCString(from code: FourCharCode) -> String {
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xFF),
            UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF),
            UInt8(code & 0xFF)
        ]
        let scalars = bytes.map { byte -> Character in
            (0x20...0x7E).contains(byte) ? Character(UnicodeScalar(byte)) : "?"
        }
        return String(scalars)
    }

    public static func codecDisplayName(for fourCC: String) -> String {
        switch fourCC.lowercased() {
        case "hvc1", "hev1", "h265":
            return "HEVC"
        case "avc1", "avc3", "h264":
            return "H.264"
        case "apch":
            return "ProRes 422 HQ"
        case "apcn":
            return "ProRes 422"
        case "apcs":
            return "ProRes 422 LT"
        case "apco":
            return "ProRes 422 Proxy"
        case "ap4h":
            return "ProRes 4444"
        case "ap4x":
            return "ProRes 4444 XQ"
        case "dvh1", "dvhe":
            return "Dolby Vision HEVC"
        case "av01":
            return "AV1"
        case "mp4v":
            return "MPEG-4"
        default:
            let trimmed = fourCC.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Unknown" : trimmed.uppercased()
        }
    }

    // MARK: - Container & Track Metadata Extraction

    private struct MetadataProbeResult {
        var cameraMake: String?
        var cameraModel: String?
        var captureDate: Date?
        var allStrings: [String] = []
    }

    private static func extractAllMetadata(
        from asset: AVURLAsset,
        videoTrack: AVAssetTrack
    ) async -> MetadataProbeResult {
        var result = MetadataProbeResult()
        var items: [AVMetadataItem] = []

        if let common = try? await asset.load(.commonMetadata) {
            items.append(contentsOf: common)
        }
        if let formats = try? await asset.load(.availableMetadataFormats) {
            for format in formats {
                if let formatItems = try? await asset.loadMetadata(for: format) {
                    items.append(contentsOf: formatItems)
                }
            }
        }
        if let trackFormats = try? await videoTrack.load(.availableMetadataFormats) {
            for format in trackFormats {
                if let trackItems = try? await videoTrack.loadMetadata(for: format) {
                    items.append(contentsOf: trackItems)
                }
            }
        }

        if let creationItem = try? await asset.load(.creationDate) {
            if let date = try? await creationItem.load(.dateValue) {
                result.captureDate = date
            } else if let dateStr = try? await creationItem.load(.stringValue) {
                result.captureDate = parseDateString(dateStr)
            }
        }

        for item in items {
            let commonKey = item.commonKey
            let identifierRaw = item.identifier?.rawValue.lowercased() ?? ""
            let stringVal = (try? await item.load(.stringValue))?
                .trimmingCharacters(in: .whitespacesAndNewlines)

            if let stringVal, !stringVal.isEmpty {
                result.allStrings.append(stringVal)
            }

            if commonKey == .commonKeyMake || identifierRaw.hasSuffix("/make") || identifierRaw.contains("manufacturer") {
                if result.cameraMake == nil, let stringVal, !stringVal.isEmpty {
                    result.cameraMake = stringVal
                }
            } else if commonKey == .commonKeyModel || identifierRaw.hasSuffix("/model") {
                if result.cameraModel == nil, let stringVal, !stringVal.isEmpty {
                    result.cameraModel = stringVal
                }
            } else if commonKey == .commonKeyCreationDate || identifierRaw.contains("creationdate") {
                if result.captureDate == nil {
                    if let date = try? await item.load(.dateValue) {
                        result.captureDate = date
                    } else if let stringVal {
                        result.captureDate = parseDateString(stringVal)
                    }
                }
            } else if let dataVal = try? await item.load(.dataValue), !dataVal.isEmpty {
                if let decoded = extractPrintableASCII(from: dataVal) {
                    result.allStrings.append(decoded)
                    if result.cameraMake == nil, decoded.localizedCaseInsensitiveContains("Canon") {
                        result.cameraMake = "Canon"
                    }
                }
            }
        }

        if result.cameraMake == nil,
           let model = result.cameraModel,
           model.localizedCaseInsensitiveContains("Canon") {
            result.cameraMake = "Canon"
        }

        return result
    }

    private static func parseDateString(_ string: String) -> Date? {
        let isoWithFraction = ISO8601DateFormatter()
        isoWithFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = isoWithFraction.date(from: string) {
            return date
        }
        let isoStandard = ISO8601DateFormatter()
        isoStandard.formatOptions = [.withInternetDateTime]
        return isoStandard.date(from: string)
    }

    private static func extractPrintableASCII(from data: Data) -> String? {
        var scalars: [UnicodeScalar] = []
        scalars.reserveCapacity(min(data.count, 256))
        for byte in data.prefix(512) {
            if (0x20...0x7E).contains(byte) {
                scalars.append(UnicodeScalar(byte))
            } else if scalars.last != " " {
                scalars.append(" ")
            }
        }
        let text = String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.count >= 3 ? text : nil
    }

    // MARK: - Canon Log 3 Heuristic

    /// Evaluates whether a clip is likely Canon Log 3 based on container atoms, transfer tags,
    /// bit depth, chroma subsampling, and camera/filename origin.
    public static func detectLogProfileHint(
        filename: String,
        cameraMake: String?,
        cameraModel: String?,
        metadataStrings: [String],
        bitDepth: Int?,
        chromaSubsampling: ChromaSubsampling?,
        transferFunction: String?
    ) -> LogProfileHint {
        let transferLower = transferFunction?.lowercased() ?? ""

        // Exclude explicit HDR transfer curves (HLG / PQ).
        if transferLower.contains("hlg") ||
            transferLower.contains("2100") ||
            transferLower.contains("2084") ||
            transferLower.contains("arib_std_b67") ||
            transferLower.contains("pq") {
            return .none
        }

        // Explicit Canon Log 3 atom or transfer tag.
        let allTextLower = ([cameraMake, cameraModel].compactMap { $0 } + metadataStrings)
            .joined(separator: " ")
            .lowercased()
        if transferLower.contains("canonlog3") ||
            transferLower.contains("c-log3") ||
            allTextLower.contains("canonlog3") ||
            allTextLower.contains("canon log 3") ||
            allTextLower.contains("c-log3") {
            return .canonLog3Probable
        }

        let isCanonCamera = allTextLower.contains("canon") || isCanonFilename(filename)
        guard isCanonCamera,
              (bitDepth ?? 0) >= 10,
              chromaSubsampling == .yuv422 else {
            return .none
        }

        let transferAllowsLog = transferFunction == nil ||
            transferLower.isEmpty ||
            transferLower == "linear"
        return transferAllowsLog ? .canonLog3Probable : .none
    }

    private static func isCanonFilename(_ filename: String) -> Bool {
        let upper = filename.uppercased()
        if upper.hasPrefix("MVI_") {
            return true
        }
        // Canon Cinema EOS / hybrid naming such as C0001.MP4
        let stem = URL(fileURLWithPath: upper).deletingPathExtension().lastPathComponent
        if stem.hasPrefix("C"), stem.count >= 5 {
            let digits = stem.dropFirst().prefix(4)
            return digits.allSatisfy(\.isNumber)
        }
        return false
    }

    // MARK: - Formatting Helpers

    /// Formats a duration in seconds as `MM:SS` or `H:MM:SS` for library cards.
    public static func formatDuration(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "00:00" }
        let totalSeconds = Int(seconds.rounded(.down))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let secs = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    /// Formats a playhead position as SMPTE-style non-drop-frame `HH:MM:SS:FF`.
    public static func formatTimecode(seconds: Double, fps: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "00:00:00:00" }
        let safeFPS = max(1.0, fps.isFinite ? fps.rounded() : 24.0)
        let totalFrames = Int((seconds * safeFPS).rounded(.down))
        let fpsInt = Int(safeFPS)
        let frames = totalFrames % fpsInt
        let totalSeconds = totalFrames / fpsInt
        let secs = totalSeconds % 60
        let minutes = (totalSeconds / 60) % 60
        let hours = totalSeconds / 3600
        return String(format: "%02d:%02d:%02d:%02d", hours, minutes, secs, frames)
    }
}
