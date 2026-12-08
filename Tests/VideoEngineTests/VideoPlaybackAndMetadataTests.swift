import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import EditEngine
import Metal
import QuartzCore
@testable import VideoEngine
import XCTest

/// Playback transport, J/K/L state machine, `hvcC` metadata probing,
/// zero-copy `VideoPlayerController` lifecycle, and hover-scrub tests.
final class VideoPlaybackAndMetadataTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("VideoPlaybackAndMetadataTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        try super.tearDownWithError()
    }

    // MARK: - Supported Formats

    func testSupportedVideoExtensions() {
        XCTAssertTrue(VideoSupportedFormats.isSupportedVideo(URL(fileURLWithPath: "/tmp/MVI_0001.MP4")))
        XCTAssertTrue(VideoSupportedFormats.isSupportedVideo(URL(fileURLWithPath: "/tmp/clip.mov")))
        XCTAssertTrue(VideoSupportedFormats.isSupportedVideo(URL(fileURLWithPath: "/tmp/clip.m4v")))
        XCTAssertTrue(VideoSupportedFormats.isSupportedVideo(URL(fileURLWithPath: "/tmp/clip.MTS")))
        XCTAssertTrue(VideoSupportedFormats.isSupportedVideo(URL(fileURLWithPath: "/tmp/clip.m2ts")))
        XCTAssertTrue(VideoSupportedFormats.isSupportedVideo(URL(fileURLWithPath: "/tmp/clip.MXF")))
        XCTAssertFalse(VideoSupportedFormats.isSupportedVideo(URL(fileURLWithPath: "/tmp/IMG_0001.CR3")))
        XCTAssertFalse(VideoSupportedFormats.isSupportedVideo(URL(fileURLWithPath: "/tmp/lut.cube")))
        XCTAssertTrue(VideoSupportedFormats.isSupportedExtension(".mp4"))
        XCTAssertTrue(VideoSupportedFormats.isSupportedContentType(.mpeg4Movie))
        XCTAssertFalse(VideoSupportedFormats.isSupportedContentType(.jpeg))
    }

    func testAVFoundationReadabilityCheck() async throws {
        let missing = tempDirectory.appendingPathComponent("missing.mp4")
        let missingReadable = await VideoSupportedFormats.isAVFoundationReadable(missing)
        XCTAssertFalse(missingReadable)

        let clipURL = try await synthesizeTestVideo(
            filename: "readable.mp4",
            fileType: .mp4,
            width: 160,
            height: 90,
            frameCount: 6,
            fps: 24
        )
        let readable = await VideoSupportedFormats.isAVFoundationReadable(clipURL)
        XCTAssertTrue(readable)
    }

    // MARK: - Preferred Pixel Formats

    func testPreferredPixelFormatPreserves10Bit422() {
        let r6vMeta = VideoAssetMetadata(
            durationSeconds: 10.0,
            nominalFrameRate: 23.976,
            pixelWidth: 3840,
            pixelHeight: 2160,
            codecFourCC: "hvc1",
            codecDisplayName: "HEVC",
            bitDepth: 10,
            chromaSubsampling: .yuv422,
            isFullRange: false,
            logProfileHint: .canonLog3Probable
        )
        XCTAssertEqual(
            VideoPlayerController.preferredPixelFormat(for: r6vMeta),
            kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
        )
        let formats = VideoPlayerController.preferredPixelFormats(for: r6vMeta)
        XCTAssertEqual(formats.first, kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange)
        XCTAssertTrue(formats.contains(kCVPixelFormatType_422YpCbCr10BiPlanarFullRange))
        XCTAssertTrue(formats.contains(kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange))
        XCTAssertTrue(formats.contains(kCVPixelFormatType_64RGBAHalf))

        let full422Meta = VideoAssetMetadata(
            durationSeconds: 5.0,
            nominalFrameRate: 24.0,
            pixelWidth: 1920,
            pixelHeight: 1080,
            codecFourCC: "hvc1",
            codecDisplayName: "HEVC",
            bitDepth: 10,
            chromaSubsampling: .yuv422,
            isFullRange: true
        )
        XCTAssertEqual(
            VideoPlayerController.preferredPixelFormat(for: full422Meta),
            kCVPixelFormatType_422YpCbCr10BiPlanarFullRange
        )

        let eightBit420Meta = VideoAssetMetadata(
            durationSeconds: 5.0,
            nominalFrameRate: 30.0,
            pixelWidth: 1920,
            pixelHeight: 1080,
            codecFourCC: "avc1",
            codecDisplayName: "H.264",
            bitDepth: 8,
            chromaSubsampling: .yuv420,
            isFullRange: false
        )
        XCTAssertEqual(
            VideoPlayerController.preferredPixelFormat(for: eightBit420Meta),
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        )

        // Unknown metadata still prioritizes 10-bit bi-planar formats ahead of 8-bit fallbacks
        let unknownFormats = VideoPlayerController.preferredPixelFormats(for: nil)
        XCTAssertEqual(unknownFormats.first, kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange)
        XCTAssertTrue(unknownFormats.contains(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange))
    }

    // MARK: - Formatting

    func testTimecodeAndDurationFormatting() {
        XCTAssertEqual(VideoMetadataExtractor.formatDuration(65.2), "01:05")
        XCTAssertEqual(VideoMetadataExtractor.formatDuration(3661.0), "1:01:01")
        XCTAssertEqual(VideoMetadataExtractor.formatTimecode(seconds: 1.5, fps: 24.0), "00:00:01:12")
    }

    // MARK: - TransportStateMachine

    func testJKLShuttleAndSpaceTransitions() {
        var sm = TransportStateMachine(durationSeconds: 20.0)

        // Forward ladder: 0 -> 1 -> 2 -> 4 -> 4
        XCTAssertEqual(sm.handle(.shuttleForward, currentSeconds: 2.0), .setRate(1.0))
        XCTAssertEqual(sm.rate, 1.0)
        XCTAssertEqual(sm.handle(.shuttleForward, currentSeconds: 2.5), .setRate(2.0))
        XCTAssertEqual(sm.rate, 2.0)
        XCTAssertEqual(sm.handle(.shuttleForward, currentSeconds: 3.0), .setRate(4.0))
        XCTAssertEqual(sm.rate, 4.0)
        XCTAssertEqual(sm.handle(.shuttleForward, currentSeconds: 3.5), .setRate(4.0))
        XCTAssertEqual(sm.rate, 4.0)

        // Pressing J from forward immediately flips to -1x, then -2x, -4x, -4x
        XCTAssertEqual(sm.handle(.shuttleReverse, currentSeconds: 4.0), .setRate(-1.0))
        XCTAssertEqual(sm.rate, -1.0)
        XCTAssertEqual(sm.handle(.shuttleReverse, currentSeconds: 3.5), .setRate(-2.0))
        XCTAssertEqual(sm.rate, -2.0)
        XCTAssertEqual(sm.handle(.shuttleReverse, currentSeconds: 3.0), .setRate(-4.0))
        XCTAssertEqual(sm.rate, -4.0)
        XCTAssertEqual(sm.handle(.shuttleReverse, currentSeconds: 2.5), .setRate(-4.0))

        // Pressing L from reverse immediately flips to +1x
        XCTAssertEqual(sm.handle(.shuttleForward, currentSeconds: 2.5), .setRate(1.0))
        XCTAssertEqual(sm.rate, 1.0)

        // K pauses
        XCTAssertEqual(sm.handle(.pause, currentSeconds: 3.0), .setRate(0.0))
        XCTAssertFalse(sm.isPlaying)

        // Space toggles play/pause and rewinds to In if at Out
        XCTAssertEqual(sm.handle(.togglePlayPause, currentSeconds: 3.0), .setRate(1.0))
        XCTAssertEqual(sm.handle(.togglePlayPause, currentSeconds: 4.0), .setRate(0.0))
        XCTAssertEqual(
            sm.handle(.togglePlayPause, currentSeconds: 20.0),
            .seekAndSetRate(seconds: 0.0, rate: 1.0)
        )
    }

    func testLongGOPSteppedReverseFallbackAndCapabilityClamping() {
        var sm = TransportStateMachine(
            durationSeconds: 15.0,
            capabilities: .forwardOnly
        )

        // Long-GOP stream reporting canPlayReverse == false uses .steppedReverse(speed:)
        XCTAssertEqual(sm.handle(.shuttleReverse, currentSeconds: 8.0), .steppedReverse(speed: -1.0))
        XCTAssertEqual(sm.rate, -1.0)
        XCTAssertEqual(sm.handle(.shuttleReverse, currentSeconds: 7.5), .steppedReverse(speed: -2.0))
        XCTAssertEqual(sm.rate, -2.0)
        XCTAssertEqual(sm.handle(.shuttleReverse, currentSeconds: 7.0), .steppedReverse(speed: -4.0))
        XCTAssertEqual(sm.rate, -4.0)

        // K or Space cleanly stops stepped reverse
        XCTAssertEqual(sm.handle(.pause, currentSeconds: 6.5), .setRate(0.0))
        XCTAssertEqual(sm.rate, 0.0)

        // Capability clamping when fast forward / fast reverse are unsupported
        sm.capabilities = PlaybackCapabilities(
            canPlayFastForward: false,
            canPlayReverse: true,
            canPlayFastReverse: false,
            canPlaySlowReverse: false
        )
        XCTAssertEqual(sm.handle(.shuttleForward, currentSeconds: 1.0), .setRate(1.0))
        XCTAssertEqual(sm.handle(.shuttleForward, currentSeconds: 1.5), .setRate(1.0))
        XCTAssertEqual(sm.handle(.shuttleReverse, currentSeconds: 2.0), .setRate(-1.0))
        XCTAssertEqual(sm.handle(.shuttleReverse, currentSeconds: 1.5), .setRate(-1.0))
    }

    func testFrameSteppingInOutInvariantsAndLooping() {
        var sm = TransportStateMachine(durationSeconds: 10.0)

        // Frame stepping pauses first
        _ = sm.handle(.shuttleForward, currentSeconds: 2.0)
        XCTAssertEqual(sm.handle(.stepFrame(1), currentSeconds: 2.0), .stepFrames(1))
        XCTAssertEqual(sm.rate, 0.0)
        XCTAssertEqual(sm.handle(.stepFrame(-1), currentSeconds: 2.04), .stepFrames(-1))
        XCTAssertEqual(sm.rate, 0.0)

        // Mark In at 2.0s, Out at 6.0s
        let inAction = sm.handle(.markIn, currentSeconds: 2.0)
        guard case .updateRange(let r1) = inAction else {
            return XCTFail("Expected updateRange for markIn")
        }
        XCTAssertEqual(r1.inPoint?.seconds ?? -1, 2.0, accuracy: 0.005)
        XCTAssertNil(r1.outPoint)

        let outAction = sm.handle(.markOut, currentSeconds: 6.0)
        guard case .updateRange(let r2) = outAction else {
            return XCTFail("Expected updateRange for markOut")
        }
        XCTAssertEqual(r2.inPoint?.seconds ?? -1, 2.0, accuracy: 0.005)
        XCTAssertEqual(r2.outPoint?.seconds ?? -1, 6.0, accuracy: 0.005)

        // Marking In past Out clears Out
        let pastOut = sm.handle(.markIn, currentSeconds: 7.0)
        guard case .updateRange(let r3) = pastOut else {
            return XCTFail("Expected updateRange")
        }
        XCTAssertEqual(r3.inPoint?.seconds ?? -1, 7.0, accuracy: 0.005)
        XCTAssertNil(r3.outPoint)

        // Marking Out before In clears In
        let beforeIn = sm.handle(.markOut, currentSeconds: 4.0)
        guard case .updateRange(let r4) = beforeIn else {
            return XCTFail("Expected updateRange")
        }
        XCTAssertNil(r4.inPoint)
        XCTAssertEqual(r4.outPoint?.seconds ?? -1, 4.0, accuracy: 0.005)

        // Re-establish In=2.0, Out=5.0 and verify boundary clamp + loop
        _ = sm.handle(.markIn, currentSeconds: 2.0)
        _ = sm.handle(.markOut, currentSeconds: 5.0)

        // 4x forward overshoot past Out=5.0s clamps back to exact 5.0s and pauses
        _ = sm.handle(.shuttleForward, currentSeconds: 3.0)
        _ = sm.handle(.shuttleForward, currentSeconds: 3.5)
        _ = sm.handle(.shuttleForward, currentSeconds: 4.0)
        XCTAssertEqual(
            sm.checkBoundary(currentSeconds: 5.12),
            .seekAndSetRate(seconds: 5.0, rate: 0.0)
        )
        XCTAssertEqual(sm.rate, 0.0)

        // Enable loop: forward past Out seeks to In keeping rate, reverse past In seeks to Out keeping rate
        XCTAssertEqual(sm.handle(.toggleLoop, currentSeconds: 3.0), .setLoopEnabled(true))
        _ = sm.handle(.shuttleForward, currentSeconds: 3.0)
        _ = sm.handle(.shuttleForward, currentSeconds: 3.5)
        XCTAssertEqual(
            sm.checkBoundary(currentSeconds: 5.05),
            .seekAndSetRate(seconds: 2.0, rate: 2.0)
        )
        _ = sm.handle(.shuttleReverse, currentSeconds: 3.0)
        XCTAssertEqual(
            sm.checkBoundary(currentSeconds: 1.98),
            .seekAndSetRate(seconds: 5.0, rate: -1.0)
        )

        // Clear In/Out
        XCTAssertEqual(sm.handle(.clearInOut, currentSeconds: 3.0), .updateRange(.full))
        XCTAssertEqual(sm.effectiveInSeconds, 0.0)
        XCTAssertEqual(sm.effectiveOutSeconds, 10.0)
    }

    // MARK: - hvcC Parsing & Canon Log 3 Heuristic

    func testHVCCConfigurationParsingAndLogProfileHeuristic() {
        // Construct a 23-byte synthetic ISO/IEC 14496-15 hvcC record (10-bit 4:2:2)
        var hvcc422_10 = Data(repeating: 0, count: 23)
        hvcc422_10[0] = 1
        hvcc422_10[16] = 0xFC | 2 // chromaFormat = 2 (4:2:2)
        hvcc422_10[17] = 0xF8 | 2 // bitDepthLumaMinus8 = 2 -> 10-bit

        let parsed422 = VideoMetadataExtractor.parseHVCCConfiguration(hvcc422_10)
        XCTAssertEqual(parsed422.bitDepth, 10)
        XCTAssertEqual(parsed422.chromaSubsampling, .yuv422)

        // Test sliced Data with non-zero startIndex (12-bit 4:4:4)
        var padded = Data([0xAA, 0xBB, 0xCC])
        var hvcc444_12 = Data(repeating: 0, count: 23)
        hvcc444_12[16] = 3
        hvcc444_12[17] = 4
        padded.append(hvcc444_12)
        let slice = padded.subdata(in: 3..<padded.count)
        let parsedSlice = VideoMetadataExtractor.parseHVCCConfiguration(slice)
        XCTAssertEqual(parsedSlice.bitDepth, 12)
        XCTAssertEqual(parsedSlice.chromaSubsampling, .yuv444)

        // 8-bit 4:2:0
        var hvcc420_8 = Data(repeating: 0, count: 22)
        hvcc420_8[16] = 1
        hvcc420_8[17] = 0
        let parsed420 = VideoMetadataExtractor.parseHVCCConfiguration(hvcc420_8)
        XCTAssertEqual(parsed420.bitDepth, 8)
        XCTAssertEqual(parsed420.chromaSubsampling, .yuv420)

        // Truncated atom returns (nil, nil)
        let truncated = VideoMetadataExtractor.parseHVCCConfiguration(Data(repeating: 0, count: 18))
        XCTAssertNil(truncated.bitDepth)
        XCTAssertNil(truncated.chromaSubsampling)

        // Canon Log 3 detection heuristic
        XCTAssertEqual(
            VideoMetadataExtractor.detectLogProfileHint(
                filename: "MVI_0042.MP4",
                cameraMake: "Canon",
                cameraModel: "Canon EOS R6 V",
                metadataStrings: [],
                bitDepth: 10,
                chromaSubsampling: .yuv422,
                transferFunction: nil
            ),
            .canonLog3Probable
        )
        // HLG/PQ HDR is excluded
        XCTAssertEqual(
            VideoMetadataExtractor.detectLogProfileHint(
                filename: "MVI_0042.MP4",
                cameraMake: "Canon",
                cameraModel: "Canon EOS R6 V",
                metadataStrings: [],
                bitDepth: 10,
                chromaSubsampling: .yuv422,
                transferFunction: "ITU_R_2100_HLG"
            ),
            .none
        )
        // 8-bit 4:2:0 is excluded
        XCTAssertEqual(
            VideoMetadataExtractor.detectLogProfileHint(
                filename: "MVI_0042.MP4",
                cameraMake: "Canon",
                cameraModel: "Canon EOS R6 V",
                metadataStrings: [],
                bitDepth: 8,
                chromaSubsampling: .yuv420,
                transferFunction: nil
            ),
            .none
        )
    }

    // MARK: - Offline Synthesized Video Metadata & Poster Extraction

    func testMetadataExtractionAndPosterOnRotatedSynthesizedClip() async throws {
        // Synthesize a 320x180 landscape buffer with a 90° CW preferredTransform -> 180x320 upright
        let clipURL = try await synthesizeTestVideo(
            filename: "MVI_1234.MOV",
            fileType: .mov,
            width: 320,
            height: 180,
            frameCount: 12,
            fps: 24,
            preferredTransform: CGAffineTransform(rotationAngle: .pi / 2),
            cameraMake: "Canon",
            cameraModel: "Canon EOS R6 V"
        )

        let extractor = VideoMetadataExtractor()
        let meta = try await extractor.extractMetadata(from: clipURL)

        XCTAssertEqual(meta.pixelWidth, 180)
        XCTAssertEqual(meta.pixelHeight, 320)
        XCTAssertGreaterThan(meta.durationSeconds, 0.3)
        XCTAssertEqual(meta.nominalFrameRate, 24.0, accuracy: 1.0)
        XCTAssertFalse(meta.codecFourCC.isEmpty)
        XCTAssertEqual(meta.cameraMake, "Canon")
        XCTAssertEqual(meta.cameraModel, "Canon EOS R6 V")
        XCTAssertGreaterThan(meta.fileSizeBytes ?? 0, 0)

        let poster = await extractor.extractPosterThumbnail(from: clipURL, maxPixelSize: 240)
        XCTAssertNotNil(poster)
        if let poster {
            XCTAssertGreaterThan(poster.height, poster.width, "Poster should honor 90-degree preferredTransform")
        }

        // Synthesize an HEVC clip so real container `hvcC` atom parsing is exercised end-to-end
        let hevcURL = try await synthesizeTestVideo(
            filename: "hevc_probe.mp4",
            fileType: .mp4,
            codec: .hevc,
            width: 192,
            height: 108,
            frameCount: 8,
            fps: 24
        )
        let hevcMeta = try await extractor.extractMetadata(from: hevcURL)
        XCTAssertEqual(hevcMeta.codecDisplayName, "HEVC")
        XCTAssertEqual(hevcMeta.pixelWidth, 192)
        XCTAssertEqual(hevcMeta.pixelHeight, 108)
        XCTAssertNotNil(hevcMeta.bitDepth)
        XCTAssertNotNil(hevcMeta.chromaSubsampling)
    }

    // MARK: - VideoPlayerController Load / Unload / Generation / Rapid Switch

    @MainActor
    func testPlayerControllerLoadUnloadAndGenerationSafety() async throws {
        let clipA = try await synthesizeTestVideo(
            filename: "playback_rotated.mov",
            fileType: .mov,
            width: 192,
            height: 108,
            frameCount: 16,
            fps: 24,
            preferredTransform: CGAffineTransform(rotationAngle: .pi / 2)
        )
        let clipB = try await synthesizeTestVideo(
            filename: "playback_upright.mov",
            fileType: .mov,
            width: 192,
            height: 108,
            frameCount: 12,
            fps: 24,
            preferredTransform: .identity
        )

        let mockRenderer = MockVideoRenderer()
        let controller = VideoPlayerController(renderer: mockRenderer)
        var capturedRanges: [VideoClipRange] = []
        controller.onRangeChanged = { capturedRanges.append($0) }

        // Rapidly switch clipA -> clipB to verify monotonic loadGeneration rejects stale clipA updates
        controller.loadClip(url: clipA, metadata: nil, range: .full)
        controller.loadClip(url: clipB, metadata: nil, range: .full)

        let readyB = await waitUntil(timeoutSeconds: 3.0) {
            controller.isReadyToPlay && mockRenderer.lastOrientation == .upright
        }
        XCTAssertTrue(readyB)
        XCTAssertGreaterThan(controller.durationSeconds, 0.3)

        // Load rotated clipA cleanly and verify 90-degree orientation
        controller.loadClip(url: clipA, metadata: nil, range: .full)
        let readyA = await waitUntil(timeoutSeconds: 3.0) {
            controller.isReadyToPlay && mockRenderer.lastOrientation.swapsAxes
        }
        XCTAssertTrue(readyA, "Player item should become ready and apply 90-degree orientation")

        // Seek while paused and verify In/Out callback + frame submission
        controller.seek(toSeconds: 0.25, exact: true)
        _ = await waitUntil(timeoutSeconds: 2.0) {
            mockRenderer.submittedFrameCount > 0
        }
        controller.handle(.markIn)
        XCTAssertEqual(capturedRanges.count, 1)
        XCTAssertEqual(controller.clipRange.inPoint?.seconds ?? -1, 0.25, accuracy: 0.05)

        // Start playback and confirm repeated pullFrameForDisplay at same hostTime does not overdraw
        controller.handle(.togglePlayPause)
        XCTAssertEqual(controller.playbackRate, 1.0)
        let now = CACurrentMediaTime()
        let initialCount = mockRenderer.submittedFrameCount
        controller.pullFrameForDisplay(hostTime: now)
        let afterFirstPull = mockRenderer.submittedFrameCount
        controller.pullFrameForDisplay(hostTime: now)
        XCTAssertEqual(mockRenderer.submittedFrameCount, afterFirstPull)
        XCTAssertGreaterThanOrEqual(afterFirstPull, initialCount)

        // Unload cleanly resets state and flushes renderer cache
        controller.unload()
        XCTAssertFalse(controller.isReadyToPlay)
        XCTAssertEqual(controller.playbackRate, 0)
        XCTAssertEqual(controller.durationSeconds, 0)
        XCTAssertEqual(mockRenderer.clearCacheCount, 1)
        XCTAssertEqual(mockRenderer.lastOrientation, .upright)
    }

    @MainActor
    func testPlayerControllerSteppedReverseProgressionAndLoopWrap() async throws {
        // Synthesize a 1.0s (24-frame) Long-GOP H.264 clip
        let clipURL = try await synthesizeTestVideo(
            filename: "stepped_reverse.mp4",
            fileType: .mp4,
            width: 192,
            height: 108,
            frameCount: 24,
            fps: 24
        )

        let mockRenderer = MockVideoRenderer()
        let controller = VideoPlayerController(renderer: mockRenderer)
        controller.loadClip(url: clipURL, metadata: nil, range: .full)

        let ready = await waitUntil(timeoutSeconds: 3.0) {
            controller.isReadyToPlay && controller.durationSeconds >= 0.9
        }
        XCTAssertTrue(ready)

        // Force Long-GOP forward-only capabilities to exercise !canPlayReverse stepped-reverse path
        controller.overrideCapabilitiesForTesting(.forwardOnly)

        // Seek to 0.8s and wait for initial paused frame submission
        controller.seek(toSeconds: 0.8, exact: true)
        let seekedTo08 = await waitUntil(timeoutSeconds: 2.0) {
            abs(controller.currentTimeSeconds - 0.8) < 0.08 && mockRenderer.submittedFrameCount > 0
        }
        XCTAssertTrue(seekedTo08)

        let framesBeforeReverse = mockRenderer.submittedFrameCount
        controller.handle(.shuttleReverse)
        XCTAssertEqual(controller.playbackRate, -1.0)

        // Stepped reverse must monotonically progress backward and pull frames without tolerance snap-back
        let steppedBack = await waitUntil(timeoutSeconds: 2.0) {
            controller.currentTimeSeconds < 0.65 && mockRenderer.submittedFrameCount > framesBeforeReverse
        }
        XCTAssertTrue(steppedBack, "Stepped reverse should progress backward and submit frames")

        // Verify loop wrap at In=0.3s -> Out=0.8s without infinite re-triggering
        controller.handle(.pause)
        controller.setInPoint(seconds: 0.3)
        controller.setOutPoint(seconds: 0.8)
        controller.handle(.toggleLoop)
        XCTAssertTrue(controller.isLoopEnabled)

        controller.seek(toSeconds: 0.34, exact: true)
        let nearIn = await waitUntil(timeoutSeconds: 2.0) {
            abs(controller.currentTimeSeconds - 0.34) < 0.05
        }
        XCTAssertTrue(nearIn)

        controller.handle(.shuttleReverse)
        // Should cross In=0.3s, wrap cleanly to ~0.8s, and continue stepping downward from ~0.8s
        let wrappedToOut = await waitUntil(timeoutSeconds: 2.0) {
            controller.currentTimeSeconds > 0.65
        }
        XCTAssertTrue(wrappedToOut, "Stepped reverse loop should wrap cleanly to Out point")

        let outSnapshot = controller.currentTimeSeconds
        let steppedAfterWrap = await waitUntil(timeoutSeconds: 2.0) {
            controller.currentTimeSeconds < outSnapshot - 0.05
        }
        XCTAssertTrue(steppedAfterWrap, "Stepped reverse should keep stepping backward after loop wrap")

        controller.handle(.pause)
        XCTAssertEqual(controller.playbackRate, 0)
        controller.unload()
    }

    // MARK: - VideoHoverScrubService

    func testHoverScrubBucketMappingBounds() {
        XCTAssertEqual(VideoHoverScrubService.bucketIndex(for: -0.5, bucketCount: 16), 0)
        XCTAssertEqual(VideoHoverScrubService.bucketIndex(for: 0.0, bucketCount: 16), 0)
        XCTAssertEqual(VideoHoverScrubService.bucketIndex(for: 0.5, bucketCount: 16), 8)
        XCTAssertEqual(VideoHoverScrubService.bucketIndex(for: 1.0, bucketCount: 16), 15)
        XCTAssertEqual(VideoHoverScrubService.bucketIndex(for: 2.0, bucketCount: 16), 15)
    }

    func testHoverScrubGlobalCapAndCancellation() async throws {
        let clipA = try await synthesizeTestVideo(
            filename: "scrubA.mp4",
            fileType: .mp4,
            width: 320,
            height: 180,
            frameCount: 12,
            fps: 24
        )
        let clipB = try await synthesizeTestVideo(
            filename: "scrubB.mp4",
            fileType: .mp4,
            width: 320,
            height: 180,
            frameCount: 12,
            fps: 24
        )

        let service = VideoHoverScrubService(bucketCount: 16, maxCacheEntries: 16)
        let idA = UUID()
        let idB = UUID()

        // Invalid durations must safely return nil
        let invalid = await service.scrubFrame(for: idA, url: clipA, durationSeconds: 0, normalizedPosition: 0.5)
        XCTAssertNil(invalid)
        let nanResult = await service.scrubFrame(for: idA, url: clipA, durationSeconds: .nan, normalizedPosition: 0.5)
        XCTAssertNil(nanResult)

        // Scrubbing clip A activates generator for A
        let frameA = await service.scrubFrame(for: idA, url: clipA, durationSeconds: 0.5, normalizedPosition: 0.25)
        XCTAssertNotNil(frameA)
        if let frameA {
            XCTAssertLessThanOrEqual(frameA.width, VideoHoverScrubService.defaultMaxPixelWidth)
            XCTAssertLessThanOrEqual(frameA.height, VideoHoverScrubService.defaultMaxPixelHeight)
        }
        let activeAfterA = await service.activeClipID
        XCTAssertEqual(activeAfterA, idA)

        // Switching to clip B replaces active generator globally
        let frameB = await service.scrubFrame(for: idB, url: clipB, durationSeconds: 0.5, normalizedPosition: 0.75)
        XCTAssertNotNil(frameB)
        let activeAfterB = await service.activeClipID
        XCTAssertEqual(activeAfterB, idB)

        // Cancel scrub releases active generator
        await service.cancelScrub(for: idB)
        let hasGeneratorAfterCancel = await service.hasActiveGenerator
        XCTAssertFalse(hasGeneratorAfterCancel)

        // Bounded LRU eviction test (service maxCacheEntries = 16)
        for bucket in 0..<20 {
            let pos = Double(bucket % 16) / 15.0
            let targetID = bucket < 16 ? idA : idB
            let targetURL = bucket < 16 ? clipA : clipB
            _ = await service.scrubFrame(for: targetID, url: targetURL, durationSeconds: 0.5, normalizedPosition: pos)
        }
        let boundedCount = await service.cachedEntryCount
        XCTAssertLessThanOrEqual(boundedCount, 16)

        // Invalidate removes entries for one clip while keeping others
        await service.invalidate(videoID: idA)
        let countAfterInvalidate = await service.cachedEntryCount
        XCTAssertLessThan(countAfterInvalidate, boundedCount)

        // ClearAll empties cache and generator
        await service.clearAll()
        let cacheCount = await service.cachedEntryCount
        XCTAssertEqual(cacheCount, 0)
    }

    // MARK: - Helpers

    private func synthesizeTestVideo(
        filename: String,
        fileType: AVFileType,
        codec: AVVideoCodecType = .h264,
        width: Int,
        height: Int,
        frameCount: Int,
        fps: Int32,
        preferredTransform: CGAffineTransform = .identity,
        cameraMake: String? = nil,
        cameraModel: String? = nil
    ) async throws -> URL {
        let outputURL = tempDirectory.appendingPathComponent(filename)
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try FileManager.default.removeItem(at: outputURL)
        }

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: fileType)

        var metadataItems: [AVMetadataItem] = []
        if let cameraMake {
            let makeItem = AVMutableMetadataItem()
            makeItem.identifier = .commonIdentifierMake
            makeItem.value = cameraMake as NSString
            metadataItems.append(makeItem)
        }
        if let cameraModel {
            let modelItem = AVMutableMetadataItem()
            modelItem.identifier = .commonIdentifierModel
            modelItem.value = cameraModel as NSString
            metadataItems.append(modelItem)
        }
        if !metadataItems.isEmpty {
            writer.metadata = metadataItems
        }

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = false
        input.transform = preferredTransform

        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
        )
        writer.add(input)

        guard writer.startWriting() else {
            throw writer.error ?? VideoEngineError.unreadableAsset("AVAssetWriter failed to start.")
        }
        writer.startSession(atSourceTime: .zero)

        for idx in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            let pb = try makeSolidPixelBuffer(width: width, height: height, lumaByte: UInt8((40 + idx * 8) % 255))
            let pts = CMTime(value: CMTimeValue(idx), timescale: fps)
            adaptor.append(pb, withPresentationTime: pts)
        }

        input.markAsFinished()
        await writer.finishWriting()
        if writer.status == .failed {
            throw writer.error ?? VideoEngineError.unreadableAsset("AVAssetWriter failed finishing.")
        }
        return outputURL
    }

    private func makeSolidPixelBuffer(width: Int, height: Int, lumaByte: UInt8) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let pb = pixelBuffer else {
            throw VideoEngineError.unreadableAsset("Failed to allocate test CVPixelBuffer (\(status)).")
        }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        if let base = CVPixelBufferGetBaseAddress(pb) {
            let bytesPerRow = CVPixelBufferGetBytesPerRow(pb)
            memset(base, Int32(lumaByte), bytesPerRow * height)
        }
        return pb
    }

    @MainActor
    private func waitUntil(
        timeoutSeconds: TimeInterval,
        condition: @escaping () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if condition() {
                return true
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return condition()
    }
}

private final class MockVideoRenderer: VideoFrameRendering, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var lastOrientation: VideoDisplayOrientation = .upright
    private(set) var submittedFrameCount: Int = 0
    private(set) var clearCacheCount: Int = 0

    func attachMainLayer(_ layer: CAMetalLayer?, drawableSize: CGSize) {}
    func attachWaveformLayer(_ layer: CAMetalLayer?, drawableSize: CGSize) {}
    func updateMainDrawableSize(_ size: CGSize) {}
    func updateWaveformDrawableSize(_ size: CGSize) {}

    func updateVideoOrientation(_ orientation: VideoDisplayOrientation) {
        lock.withLock {
            lastOrientation = orientation
        }
    }

    func updateGrade(_ grade: VideoGradeSettings, lutURL: URL?) {}
    func updateWaveformMode(_ mode: WaveformDisplayMode, isVisible: Bool) {}
    func updateBackgroundGray(_ gray: Float) {}

    func submitPixelBuffer(_ pixelBuffer: CVPixelBuffer, presentationTime: CMTime) {
        lock.withLock {
            submittedFrameCount += 1
        }
    }

    func renderCurrentFrame() {}

    func clearFrameAndFlushCache() {
        lock.withLock {
            clearCacheCount += 1
        }
    }
}
