import CoreMedia
import CoreVideo
import EditEngine
import Foundation
import Metal
import QuartzCore
import simd
import VideoEngine
import XCTest

/// Color science, 10-bit YCbCr, `.cube` 3D LUT, orientation, and GPU Metal grading/waveform tests.
final class VideoColorAndRenderTests: XCTestCase {
    // MARK: - Color Science & Contracts

    func testCanonLog3AnchorPointsAndRoundTrip() {
        let zeroLinear = ColorScience.CanonLog3.decode(128.0 / 1023.0)
        XCTAssertEqual(zeroLinear, 0.0, accuracy: 1e-6)

        let midGrey = ColorScience.CanonLog3.decode(351.3 / 1023.0)
        XCTAssertEqual(midGrey, 0.18, accuracy: 1e-4)

        for linear in [-0.03, -0.014, 0.0, 0.01, 0.014, 0.18, 0.9, 5.0, 12.0] {
            let encoded = ColorScience.CanonLog3.encode(linear)
            let decoded = ColorScience.CanonLog3.decode(encoded)
            XCTAssertEqual(decoded, linear, accuracy: 1e-6)
        }
    }

    func testYCbCr10BitMSBAlignedQuantization() {
        let video10 = ColorScience.YCbCrQuantization.make(bitDepth: 10, storageBitDepth: 16, fullRange: false)
        let sampledBlack = Double(64 << 6) / 65535.0
        XCTAssertEqual(sampledBlack * video10.codeScale, 64.0, accuracy: 1e-6)
        let sampledWhite = Double(940 << 6) / 65535.0
        XCTAssertEqual(sampledWhite * video10.codeScale, 940.0, accuracy: 1e-6)

        let yNorm128 = (128.0 - video10.lumaOffset) / video10.lumaRange
        let t128 = yNorm128 * video10.legalToCodeScale + video10.legalToCodeOffset
        XCTAssertEqual(t128, 128.0 / 1023.0, accuracy: 1e-9)

        let full8 = ColorScience.YCbCrQuantization.make(bitDepth: 8, storageBitDepth: 8, fullRange: true)
        XCTAssertEqual(full8.codeScale, 255.0, accuracy: 1e-9)
    }

    func testCinemaGamutMatricesPreserveWhitePoint() {
        let cgTo709 = ColorScience.gamutMatrix(
            from: ColorScience.cinemaGamutPrimaries,
            to: ColorScience.rec709Primaries
        )
        let white709 = cgTo709 * SIMD3<Double>(1, 1, 1)
        XCTAssertEqual(white709.x, 1.0, accuracy: 1e-5)
        XCTAssertEqual(white709.y, 1.0, accuracy: 1e-5)
        XCTAssertEqual(white709.z, 1.0, accuracy: 1e-5)

        let cgToP3 = ColorScience.gamutMatrix(
            from: ColorScience.cinemaGamutPrimaries,
            to: ColorScience.displayP3Primaries
        )
        let whiteP3 = cgToP3 * SIMD3<Double>(1, 1, 1)
        XCTAssertEqual(whiteP3.x, 1.0, accuracy: 1e-5)
        XCTAssertEqual(whiteP3.y, 1.0, accuracy: 1e-5)
        XCTAssertEqual(whiteP3.z, 1.0, accuracy: 1e-5)
    }

    func testUniformStructsAre16ByteAligned() {
        XCTAssertEqual(MemoryLayout<GradingUniforms>.stride, 272)
        XCTAssertEqual(MemoryLayout<GradingUniforms>.stride % 16, 0)
        XCTAssertEqual(MemoryLayout<ViewportDisplayUniforms>.stride % 16, 0)
        XCTAssertEqual(MemoryLayout<WaveformAccumulateUniforms>.stride, 32)
        XCTAssertEqual(MemoryLayout<WaveformAccumulateUniforms>.stride % 16, 0)
        XCTAssertEqual(MemoryLayout<WaveformDisplayUniforms>.stride % 16, 0)
    }

    func testVideoDisplayOrientationFromPreferredTransform() {
        let r0 = VideoDisplayOrientation(preferredTransform: .identity)
        XCTAssertEqual(r0, VideoDisplayOrientation(quarterTurns: 0, isMirrored: false))
        XCTAssertFalse(r0.swapsAxes)

        let r90 = VideoDisplayOrientation(preferredTransform: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0))
        XCTAssertEqual(r90, VideoDisplayOrientation(quarterTurns: 1, isMirrored: false))
        XCTAssertTrue(r90.swapsAxes)
        XCTAssertEqual(r90.displayDimensions(forWidth: 1920, height: 1080).width, 1080)
        XCTAssertEqual(r90.displayDimensions(forWidth: 1920, height: 1080).height, 1920)

        let r180 = VideoDisplayOrientation(preferredTransform: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 1920, ty: 1080))
        XCTAssertEqual(r180, VideoDisplayOrientation(quarterTurns: 2, isMirrored: false))

        let r270 = VideoDisplayOrientation(preferredTransform: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 1920))
        XCTAssertEqual(r270, VideoDisplayOrientation(quarterTurns: 3, isMirrored: false))
        XCTAssertTrue(r270.swapsAxes)

        let hFlip = VideoDisplayOrientation(preferredTransform: CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 1920, ty: 0))
        XCTAssertEqual(hFlip, VideoDisplayOrientation(quarterTurns: 0, isMirrored: true))

        let vFlip = VideoDisplayOrientation(preferredTransform: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 1080))
        XCTAssertEqual(vFlip, VideoDisplayOrientation(quarterTurns: 2, isMirrored: true))
    }

    func testCanonLog3Rec2020AndBT601Contracts() {
        let q10 = ColorScience.YCbCrQuantization.make(bitDepth: 10, storageBitDepth: 16, fullRange: true)
        let midGrey = 351.3 / 1023.0
        let grade = VideoGradeSettings(
            inputSpace: .canonLog3Rec2020Gamut,
            outputSpace: .rec709,
            toneMapping: .none
        )
        let rgb = ColorScience.evaluateCST(rgbPrime: SIMD3(repeating: midGrey), quantization: q10, grade: grade)
        let expected = ColorScience.Rec709Transfer.oetf(ColorScience.CanonLog3.decode(midGrey))
        XCTAssertEqual(rgb.x, expected, accuracy: 1e-4)
        XCTAssertEqual(rgb.y, expected, accuracy: 1e-4)
        XCTAssertEqual(rgb.z, expected, accuracy: 1e-4)
        XCTAssertEqual(ColorScience.bt601Luma.kr + ColorScience.bt601Luma.kg + ColorScience.bt601Luma.kb, 1.0, accuracy: 1e-9)
    }

    // MARK: - Pixel Format Descriptor

    func testPixelFormatDescriptorClassificationAndMatrixDetection() throws {
        let video10Formats: [OSType] = [
            kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
            kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            0x7034_3232, // 'p422'
            0x7034_3230  // 'p420'
        ]
        for fmt in video10Formats {
            let desc = try XCTUnwrap(VideoPixelFormatDescriptor.descriptor(for: fmt))
            XCTAssertEqual(desc.planeCount, 2)
            XCTAssertEqual(desc.lumaPixelFormat, .r16Unorm)
            XCTAssertEqual(desc.chromaPixelFormat, .rg16Unorm)
            XCTAssertEqual(desc.bitDepth, 10)
            XCTAssertEqual(desc.storageBitDepth, 16)
            XCTAssertFalse(desc.isFullRange)
            XCTAssertFalse(desc.isRGBA)
        }

        for fmt in [kCVPixelFormatType_422YpCbCr10BiPlanarFullRange, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange] {
            let desc = try XCTUnwrap(VideoPixelFormatDescriptor.descriptor(for: fmt))
            XCTAssertEqual(desc.bitDepth, 10)
            XCTAssertTrue(desc.isFullRange)
            XCTAssertEqual(desc.lumaPixelFormat, .r16Unorm)
            XCTAssertEqual(desc.chromaPixelFormat, .rg16Unorm)
        }

        let rgha = try XCTUnwrap(VideoPixelFormatDescriptor.descriptor(for: kCVPixelFormatType_64RGBAHalf))
        XCTAssertEqual(rgha.lumaPixelFormat, .rgba16Float)
        XCTAssertTrue(rgha.isRGBA)

        let l10r = try XCTUnwrap(VideoPixelFormatDescriptor.descriptor(for: kCVPixelFormatType_ARGB2101010LEPacked))
        XCTAssertEqual(l10r.lumaPixelFormat, .bgr10a2Unorm)
        XCTAssertEqual(l10r.bitDepth, 10)
        XCTAssertTrue(l10r.isRGBA)

        let fallback8 = try XCTUnwrap(VideoPixelFormatDescriptor.descriptor(for: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange))
        XCTAssertEqual(fallback8.lumaPixelFormat, .r8Unorm)
        XCTAssertEqual(fallback8.chromaPixelFormat, .rg8Unorm)
        XCTAssertEqual(fallback8.bitDepth, 8)

        // Odd-dimension x420 plane dimension query must return exact CVPixelBufferGetWidthOfPlane (7x5, not 6x4)
        let oddPB = try makeBiPlanar10BitPixelBuffer(
            width: 13,
            height: 9,
            pixelFormat: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            matrixAttachment: nil
        ) { _, _ in (512, 512, 512) }
        let plane0 = VideoPixelFormatDescriptor.planeDimensions(of: oddPB, plane: 0)
        let plane1 = VideoPixelFormatDescriptor.planeDimensions(of: oddPB, plane: 1)
        XCTAssertEqual(plane0.width, 13)
        XCTAssertEqual(plane0.height, 9)
        XCTAssertEqual(plane1.width, 7)
        XCTAssertEqual(plane1.height, 5)

        // Matrix attachment detection
        let pb2020 = try makeBiPlanar10BitPixelBuffer(
            width: 4,
            height: 4,
            pixelFormat: kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
            matrixAttachment: kCVImageBufferYCbCrMatrix_ITU_R_2020
        ) { _, _ in (512, 512, 512) }
        XCTAssertEqual(
            VideoPixelFormatDescriptor.lumaCoefficients(for: pb2020, inputColorSpace: .rec709),
            ColorScience.rec2020Luma
        )

        let pb601 = try makeBiPlanar10BitPixelBuffer(
            width: 4,
            height: 4,
            pixelFormat: kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
            matrixAttachment: kCVImageBufferYCbCrMatrix_ITU_R_601_4
        ) { _, _ in (512, 512, 512) }
        XCTAssertEqual(
            VideoPixelFormatDescriptor.lumaCoefficients(for: pb601, inputColorSpace: .rec709),
            ColorScience.bt601Luma
        )

        XCTAssertEqual(
            VideoPixelFormatDescriptor.lumaCoefficients(for: oddPB, inputColorSpace: .canonLog3Rec2020Gamut),
            ColorScience.rec2020Luma
        )
        XCTAssertEqual(
            VideoPixelFormatDescriptor.lumaCoefficients(for: oddPB, inputColorSpace: .rec709),
            ColorScience.rec709Luma
        )
    }

    // MARK: - Cube LUT Parser & Cache

    func testCubeLUTParserCustomDomainAndValidationErrors() throws {
        let validCube = """
        # Header comment
        TITLE "Custom Domain Cube"

        LUT_3D_SIZE 2
        DOMAIN_MIN -0.1 0.0 0.2
        DOMAIN_MAX 1.1 1.0 1.2 # trailing comment

        0.0 0.0 0.0
        1.0 0.0 0.0
        0.0 1.0 0.0
        1.0 1.0 0.0
        0.0 0.0 1.0
        1.0 0.0 1.0
        0.0 1.0 1.0
        1.0 1.0 1.0
        """
        let parsed = try CubeLUTParser.parse(contents: validCube)
        XCTAssertEqual(parsed.title, "Custom Domain Cube")
        XCTAssertEqual(parsed.dimension, 2)
        XCTAssertEqual(parsed.domainMin, SIMD3<Float>(-0.1, 0.0, 0.2))
        XCTAssertEqual(parsed.domainMax, SIMD3<Float>(1.1, 1.0, 1.2))
        XCTAssertEqual(parsed.entries.count, 8)
        XCTAssertEqual(parsed.entries[1], SIMD3<Float>(1.0, 0.0, 0.0))

        XCTAssertThrowsError(try CubeLUTParser.parse(contents: "LUT_1D_SIZE 256\n")) { error in
            XCTAssertEqual(error as? CubeLUTError, .unsupported1DLUT)
        }
        XCTAssertThrowsError(try CubeLUTParser.parse(contents: "0.0 0.0 0.0\n")) { error in
            XCTAssertEqual(error as? CubeLUTError, .missingLUT3DSize)
        }
        XCTAssertThrowsError(try CubeLUTParser.parse(contents: "LUT_3D_SIZE 1\n")) { error in
            XCTAssertEqual(error as? CubeLUTError, .invalidLUTSize(1))
        }
        XCTAssertThrowsError(try CubeLUTParser.parse(contents: "LUT_3D_SIZE 66\n")) { error in
            XCTAssertEqual(error as? CubeLUTError, .invalidLUTSize(66))
        }
        XCTAssertThrowsError(try CubeLUTParser.parse(contents: "LUT_3D_SIZE 2\n0 0 0\n")) { error in
            XCTAssertEqual(error as? CubeLUTError, .entryCountMismatch(expected: 8, actual: 1))
        }
        XCTAssertThrowsError(try CubeLUTParser.parse(contents: "LUT_3D_SIZE 2\nDOMAIN_MIN 1 0 0\nDOMAIN_MAX 1 1 1\n")) { error in
            guard case .invalidDomain = error as? CubeLUTError else {
                return XCTFail("Expected invalidDomain, got \(error)")
            }
        }
        XCTAssertThrowsError(try CubeLUTParser.parse(contents: "LUT_3D_SIZE 2\n0.0 0.0 nope\n")) { error in
            guard case .malformedLine = error as? CubeLUTError else {
                return XCTFail("Expected malformedLine, got \(error)")
            }
        }
    }

    func testCubeLUTTextureCacheLRUAndMTimeInvalidation() throws {
        let device = try requireMetalDevice()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MovingLUTCacheTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let lutA = tempDir.appendingPathComponent("a.cube")
        let lutB = tempDir.appendingPathComponent("b.cube")
        let lutC = tempDir.appendingPathComponent("c.cube")

        try makeIdentityCubeText(scale: 1.0).write(to: lutA, atomically: true, encoding: .utf8)
        try makeIdentityCubeText(scale: 0.8).write(to: lutB, atomically: true, encoding: .utf8)
        try makeIdentityCubeText(scale: 0.6).write(to: lutC, atomically: true, encoding: .utf8)

        let cache = CubeLUTTextureCache(device: device, maxEntries: 2)
        _ = try cache.texture(for: lutA)
        _ = try cache.texture(for: lutB)
        XCTAssertEqual(cache.count, 2)

        // Touch A so B becomes least recently used
        XCTAssertNotNil(cache.cachedTexture(for: lutA))

        // Insert C -> B should be evicted
        _ = try cache.texture(for: lutC)
        XCTAssertEqual(cache.count, 2)
        XCTAssertNotNil(cache.cachedTexture(for: lutA))
        XCTAssertNil(cache.cachedTexture(for: lutB))
        XCTAssertNotNil(cache.cachedTexture(for: lutC))

        // Modify A on disk with a future mtime -> cache.texture(for:) must reload
        let firstTex = try XCTUnwrap(cache.cachedTexture(for: lutA)?.texture)
        try makeIdentityCubeText(scale: 0.25).write(to: lutA, atomically: true, encoding: .utf8)
        let futureDate = Date().addingTimeInterval(15)
        try FileManager.default.setAttributes([.modificationDate: futureDate], ofItemAtPath: lutA.path)

        let reloaded = try cache.texture(for: lutA)
        XCTAssertFalse(reloaded.texture === firstTex)
    }

    // MARK: - GPU Shader & Render Verification

    func testRuntimeShaderLibraryCompilesOnMetalDevice() throws {
        let device = try requireMetalDevice()
        let lib = try VideoShaderLibrary.shared(for: device)
        XCTAssertEqual(lib.device.registryID, device.registryID)
    }

    func testGPU10BitX422AndX420GradingMatchesCPUReference() throws {
        let device = try requireMetalDevice()
        let renderer = try VideoMetalRenderer(device: device, commandQueue: device.makeCommandQueue())

        // Test 1: 10-bit 4:2:2 video-range ('x422') Canon Log 3 / Cinema Gamut -> Display P3 (softRollOff & none)
        let testPoints: [(y: UInt16, cb: UInt16, cr: UInt16)] = [
            (64, 512, 512),   // superblack
            (128, 512, 512),  // 0% linear reflectance
            (351, 512, 512),  // 18% middle grey
            (512, 460, 560),  // mid-tone warm chroma
            (720, 580, 440),  // saturated cool chroma
            (940, 512, 512),  // legal white
            (1023, 512, 512)  // superwhite
        ]
        // Use pairs of pixels (2 columns per sample) so 4:2:2 chroma matches exact sample per pair
        let width = testPoints.count * 2
        let height = 4

        let pbX422 = try makeBiPlanar10BitPixelBuffer(
            width: width,
            height: height,
            pixelFormat: kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
            matrixAttachment: kCVImageBufferYCbCrMatrix_ITU_R_709_2
        ) { x, _ in
            testPoints[x / 2]
        }

        let grades: [(VideoGradeSettings, ColorScience.LumaCoefficients, ColorScience.YCbCrQuantization)] = [
            (
                VideoGradeSettings(inputSpace: .canonLog3CinemaGamut, outputSpace: .displayP3, toneMapping: .softRollOff),
                ColorScience.rec709Luma,
                ColorScience.YCbCrQuantization.make(bitDepth: 10, storageBitDepth: 16, fullRange: false)
            ),
            (
                VideoGradeSettings(inputSpace: .canonLog3CinemaGamut, outputSpace: .rec709, toneMapping: .none),
                ColorScience.rec709Luma,
                ColorScience.YCbCrQuantization.make(bitDepth: 10, storageBitDepth: 16, fullRange: false)
            ),
            (
                VideoGradeSettings(inputSpace: .rec709, outputSpace: .rec709, toneMapping: .none),
                ColorScience.rec709Luma,
                ColorScience.YCbCrQuantization.make(bitDepth: 10, storageBitDepth: 16, fullRange: false)
            )
        ]

        for (grade, lumaCoeffs, quant) in grades {
            let outTex = try renderer.gradePixelBufferOffscreen(pbX422, grade: grade)
            XCTAssertEqual(outTex.pixelFormat, .rgba16Float)
            let pixels = readRGBA16FloatPixels(from: outTex)
            let ycbcrMatrix = ColorScience.ycbcrToRGBMatrix(lumaCoeffs)

            for (idx, pt) in testPoints.enumerated() {
                let x = idx * 2
                let gpuRGB = pixels[1 * width + x]
                XCTAssertTrue(gpuRGB.x.isFinite && gpuRGB.y.isFinite && gpuRGB.z.isFinite)

                let yNorm = (Double(pt.y) - quant.lumaOffset) / quant.lumaRange
                let cbNorm = (Double(pt.cb) - quant.chromaOffset) / quant.chromaRange
                let crNorm = (Double(pt.cr) - quant.chromaOffset) / quant.chromaRange
                let rgbPrime = ycbcrMatrix * SIMD3<Double>(yNorm, cbNorm, crNorm)
                let expected = ColorScience.evaluateCST(rgbPrime: rgbPrime, quantization: quant, grade: grade)

                XCTAssertEqual(Double(gpuRGB.x), expected.x, accuracy: 2e-3, "R mismatch at \(pt) for \(grade)")
                XCTAssertEqual(Double(gpuRGB.y), expected.y, accuracy: 2e-3, "G mismatch at \(pt) for \(grade)")
                XCTAssertEqual(Double(gpuRGB.z), expected.z, accuracy: 2e-3, "B mismatch at \(pt) for \(grade)")
            }
        }

        // Test 2: 10-bit 4:2:0 video-range ('x420') BT.2020 -> Rec.709
        let pbX420 = try makeBiPlanar10BitPixelBuffer(
            width: width,
            height: height,
            pixelFormat: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            matrixAttachment: kCVImageBufferYCbCrMatrix_ITU_R_2020
        ) { x, _ in
            testPoints[x / 2]
        }
        let grade2020 = VideoGradeSettings(
            inputSpace: .canonLog3Rec2020Gamut,
            outputSpace: .rec709,
            toneMapping: .softRollOff
        )
        let out420 = try renderer.gradePixelBufferOffscreen(pbX420, grade: grade2020)
        let pixels420 = readRGBA16FloatPixels(from: out420)
        let quant420 = ColorScience.YCbCrQuantization.make(bitDepth: 10, storageBitDepth: 16, fullRange: false)
        let matrix2020 = ColorScience.ycbcrToRGBMatrix(ColorScience.rec2020Luma)

        for (idx, pt) in testPoints.enumerated() {
            let gpuRGB = pixels420[1 * width + idx * 2]
            let yNorm = (Double(pt.y) - quant420.lumaOffset) / quant420.lumaRange
            let cbNorm = (Double(pt.cb) - quant420.chromaOffset) / quant420.chromaRange
            let crNorm = (Double(pt.cr) - quant420.chromaOffset) / quant420.chromaRange
            let rgbPrime = matrix2020 * SIMD3<Double>(yNorm, cbNorm, crNorm)
            let expected = ColorScience.evaluateCST(rgbPrime: rgbPrime, quantization: quant420, grade: grade2020)

            XCTAssertEqual(Double(gpuRGB.x), expected.x, accuracy: 2e-3)
            XCTAssertEqual(Double(gpuRGB.y), expected.y, accuracy: 2e-3)
            XCTAssertEqual(Double(gpuRGB.z), expected.z, accuracy: 2e-3)
        }

        // Test 3: 10-bit 4:2:2 full-range ('xf22')
        let pbXF22 = try makeBiPlanar10BitPixelBuffer(
            width: width,
            height: height,
            pixelFormat: kCVPixelFormatType_422YpCbCr10BiPlanarFullRange,
            matrixAttachment: kCVImageBufferYCbCrMatrix_ITU_R_709_2
        ) { x, _ in
            testPoints[x / 2]
        }
        let outXF22 = try renderer.gradePixelBufferOffscreen(
            pbXF22,
            grade: VideoGradeSettings(inputSpace: .canonLog3CinemaGamut, outputSpace: .rec709, toneMapping: .none)
        )
        let pixelsXF22 = readRGBA16FloatPixels(from: outXF22)
        let quantFull = ColorScience.YCbCrQuantization.make(bitDepth: 10, storageBitDepth: 16, fullRange: true)
        let matrix709 = ColorScience.ycbcrToRGBMatrix(ColorScience.rec709Luma)
        for (idx, pt) in testPoints.enumerated() {
            let gpuRGB = pixelsXF22[1 * width + idx * 2]
            let yNorm = (Double(pt.y) - quantFull.lumaOffset) / quantFull.lumaRange
            let cbNorm = (Double(pt.cb) - quantFull.chromaOffset) / quantFull.chromaRange
            let crNorm = (Double(pt.cr) - quantFull.chromaOffset) / quantFull.chromaRange
            let rgbPrime = matrix709 * SIMD3<Double>(yNorm, cbNorm, crNorm)
            let expected = ColorScience.evaluateCST(
                rgbPrime: rgbPrime,
                quantization: quantFull,
                grade: VideoGradeSettings(inputSpace: .canonLog3CinemaGamut, outputSpace: .rec709, toneMapping: .none)
            )
            XCTAssertEqual(Double(gpuRGB.x), expected.x, accuracy: 2e-3)
            XCTAssertEqual(Double(gpuRGB.y), expected.y, accuracy: 2e-3)
            XCTAssertEqual(Double(gpuRGB.z), expected.z, accuracy: 2e-3)
        }
    }

    func testGPUAll8OrientationSymmetries() throws {
        let device = try requireMetalDevice()
        let renderer = try VideoMetalRenderer(device: device, commandQueue: device.makeCommandQueue())

        let srcW = 4
        let srcH = 2
        func sourceColor(x: Int, y: Int) -> SIMD3<Float> {
            SIMD3<Float>(
                Float(x + 1) * 0.2,
                Float(y + 1) * 0.35,
                Float(x + y * srcW + 1) * 0.1
            )
        }

        let pb = try makeRGBAHalfPixelBuffer(width: srcW, height: srcH, pixelProvider: sourceColor)
        let identityGrade = VideoGradeSettings(inputSpace: .rec709, outputSpace: .rec709, toneMapping: .none)

        for mirrored in [false, true] {
            for turns in 0..<4 {
                let orientation = VideoDisplayOrientation(quarterTurns: turns, isMirrored: mirrored)
                let outTex = try renderer.gradePixelBufferOffscreen(pb, grade: identityGrade, orientation: orientation)
                let expectedDims = orientation.displayDimensions(forWidth: srcW, height: srcH)
                XCTAssertEqual(outTex.width, expectedDims.width)
                XCTAssertEqual(outTex.height, expectedDims.height)

                let pixels = readRGBA16FloatPixels(from: outTex)
                for sy in 0..<srcH {
                    for sx in 0..<srcW {
                        let mx = mirrored ? (srcW - 1 - sx) : sx
                        let my = sy
                        let ox: Int
                        let oy: Int
                        switch turns {
                        case 0:
                            ox = mx; oy = my
                        case 1:
                            ox = srcH - 1 - my; oy = mx
                        case 2:
                            ox = srcW - 1 - mx; oy = srcH - 1 - my
                        default:
                            ox = my; oy = srcW - 1 - mx
                        }
                        let expected = sourceColor(x: sx, y: sy)
                        let actual = pixels[oy * outTex.width + ox]
                        XCTAssertEqual(actual.x, expected.x, accuracy: 2e-3, "turns=\(turns) mirrored=\(mirrored) at (\(ox),\(oy))")
                        XCTAssertEqual(actual.y, expected.y, accuracy: 2e-3, "turns=\(turns) mirrored=\(mirrored) at (\(ox),\(oy))")
                        XCTAssertEqual(actual.z, expected.z, accuracy: 2e-3, "turns=\(turns) mirrored=\(mirrored) at (\(ox),\(oy))")
                    }
                }
            }
        }
    }

    func testGPULUTTetrahedralVsTrilinearAndPlacements() throws {
        let device = try requireMetalDevice()
        let renderer = try VideoMetalRenderer(device: device, commandQueue: device.makeCommandQueue())

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MovingLUTGPUTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Non-linear 2x2x2 cube with custom domain [0.1, 0.0, 0.0] -> [0.9, 1.0, 1.0]
        // At uvw = (0.5, 0.5, 0.0):
        //   trilinear = 0.25 * (c000 + c100 + c010 + c110) = 0.25 * ((0,0,0) + (1,0,0) + (0,1,0) + (0,0,0)) = (0.25, 0.25, 0)
        //   tetrahedral (f.x>=f.y>=f.z) = 0.5*c000 + 0*c100 + 0.5*c110 + 0*c111 = (0.0, 0.0, 0.0)
        let cubeText = """
        LUT_3D_SIZE 2
        DOMAIN_MIN 0.1 0.0 0.0
        DOMAIN_MAX 0.9 1.0 1.0
        0.0 0.0 0.0
        1.0 0.0 0.0
        0.0 1.0 0.0
        0.0 0.0 0.0
        0.0 0.0 1.0
        1.0 0.0 1.0
        0.0 1.0 1.0
        1.0 1.0 1.0
        """
        let lutURL = tempDir.appendingPathComponent("simplex_test.cube")
        try cubeText.write(to: lutURL, atomically: true, encoding: .utf8)

        // Input RGB (0.5, 0.5, 0.0) maps to uvw = ((0.5-0.1)/0.8, 0.5, 0.0) = (0.5, 0.5, 0.0)
        let inputRGB = SIMD3<Float>(0.5, 0.5, 0.0)
        let pb = try makeRGBAHalfPixelBuffer(width: 2, height: 2) { _, _ in inputRGB }

        let tetGrade = VideoGradeSettings(
            inputSpace: .rec709,
            outputSpace: .rec709,
            toneMapping: .none,
            lut: VideoLUTReference(originalPath: lutURL.path),
            lutIntensity: 1.0,
            lutPlacement: .outputLook,
            lutInterpolation: .tetrahedral
        )
        let tetPixels = readRGBA16FloatPixels(from: try renderer.gradePixelBufferOffscreen(pb, grade: tetGrade, lutURL: lutURL))
        XCTAssertEqual(tetPixels[0].x, 0.0, accuracy: 2e-3)
        XCTAssertEqual(tetPixels[0].y, 0.0, accuracy: 2e-3)
        XCTAssertEqual(tetPixels[0].z, 0.0, accuracy: 2e-3)

        var triGrade = tetGrade
        triGrade.lutInterpolation = .trilinear
        let triPixels = readRGBA16FloatPixels(from: try renderer.gradePixelBufferOffscreen(pb, grade: triGrade, lutURL: lutURL))
        XCTAssertEqual(triPixels[0].x, 0.25, accuracy: 2e-3)
        XCTAssertEqual(triPixels[0].y, 0.25, accuracy: 2e-3)
        XCTAssertEqual(triPixels[0].z, 0.0, accuracy: 2e-3)

        // Intensity mix = 0.5 between input (0.5, 0.5, 0.0) and trilinear (0.25, 0.25, 0.0) -> (0.375, 0.375, 0.0)
        var halfMix = triGrade
        halfMix.lutIntensity = 0.5
        let halfPixels = readRGBA16FloatPixels(from: try renderer.gradePixelBufferOffscreen(pb, grade: halfMix, lutURL: lutURL))
        XCTAssertEqual(halfPixels[0].x, 0.375, accuracy: 2e-3)
        XCTAssertEqual(halfPixels[0].y, 0.375, accuracy: 2e-3)

        // Camera Input placement replaces CST even when input is C-Log3
        let camInputGrade = VideoGradeSettings(
            inputSpace: .canonLog3CinemaGamut,
            outputSpace: .displayP3,
            toneMapping: .softRollOff,
            lut: VideoLUTReference(originalPath: lutURL.path),
            lutIntensity: 1.0,
            lutPlacement: .cameraInput,
            lutInterpolation: .trilinear
        )
        let camPixels = readRGBA16FloatPixels(from: try renderer.gradePixelBufferOffscreen(pb, grade: camInputGrade, lutURL: lutURL))
        XCTAssertEqual(camPixels[0].x, 0.25, accuracy: 2e-3)
        XCTAssertEqual(camPixels[0].y, 0.25, accuracy: 2e-3)
        XCTAssertEqual(camPixels[0].z, 0.0, accuracy: 2e-3)
    }

    func testGPUWaveformZeroMoireUniformityAndClearState() throws {
        let device = try requireMetalDevice()
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let renderer = try VideoMetalRenderer(device: device, commandQueue: queue)

        // 1920x64 uniform 10-bit mid-grey frame (tests samplesPerBinX == 2 zero-moiré binning)
        let width = 1920
        let height = 64
        let pb = try makeBiPlanar10BitPixelBuffer(
            width: width,
            height: height,
            pixelFormat: kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
            matrixAttachment: kCVImageBufferYCbCrMatrix_ITU_R_709_2
        ) { _, _ in (502, 512, 512) } // (502 - 64) / 876 == 0.500

        let graded = try renderer.gradePixelBufferOffscreen(
            pb,
            grade: VideoGradeSettings(inputSpace: .rec709, outputSpace: .rec709, toneMapping: .none)
        )

        let config = renderer.waveformEngine.configuration
        let binByteCount = config.binWidth * config.binHeight * 4 * MemoryLayout<UInt32>.stride
        let readback = try XCTUnwrap(device.makeBuffer(length: binByteCount, options: [.storageModeShared]))

        let cmd = try XCTUnwrap(queue.makeCommandBuffer())
        let samplesPerColumn = renderer.waveformEngine.encodeAccumulate(
            commandBuffer: cmd,
            gradedTexture: graded,
            outputColorSpace: .rec709
        )
        XCTAssertEqual(samplesPerColumn, Float(2 * height), accuracy: 1e-4)

        let blit = try XCTUnwrap(cmd.makeBlitCommandEncoder())
        blit.copy(from: renderer.waveformEngine.binsBuffer, sourceOffset: 0, to: readback, destinationOffset: 0, size: binByteCount)
        blit.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        XCTAssertNil(cmd.error)

        let ptr = readback.contents().bindMemory(to: UInt32.self, capacity: config.binWidth * config.binHeight * 4)
        let expectedColumnSum = UInt32(2 * height)
        let expectedRow = Int((0.5 * 255.0 + 0.5).rounded(.down))

        for col in 0..<config.binWidth {
            var lumaSum: UInt32 = 0
            for row in 0..<config.binHeight {
                let lumaCount = ptr[(row * config.binWidth + col) * 4 + 3]
                lumaSum += lumaCount
                if row == expectedRow {
                    XCTAssertEqual(lumaCount, expectedColumnSum, "Expected uniform luma count at col \(col)")
                } else {
                    XCTAssertEqual(lumaCount, 0, "Unexpected non-zero bin at col \(col) row \(row)")
                }
            }
            XCTAssertEqual(lumaSum, expectedColumnSum, "Column \(col) total must equal \(expectedColumnSum) (no moiré striping)")
        }

        // Verify encodeClearBins zeroes the buffer cleanly
        let clearCmd = try XCTUnwrap(queue.makeCommandBuffer())
        renderer.waveformEngine.encodeClearBins(commandBuffer: clearCmd)
        let clearBlit = try XCTUnwrap(clearCmd.makeBlitCommandEncoder())
        clearBlit.copy(from: renderer.waveformEngine.binsBuffer, sourceOffset: 0, to: readback, destinationOffset: 0, size: binByteCount)
        clearBlit.endEncoding()
        clearCmd.commit()
        clearCmd.waitUntilCompleted()

        let zeroCheck = (0..<(config.binWidth * config.binHeight * 4)).allSatisfy { ptr[$0] == 0 }
        XCTAssertTrue(zeroCheck)

        // Verify waveform_display_fragment renders non-zero trace pixels across all 3 display modes
        let scopeLayer = CAMetalLayer()
        scopeLayer.device = device
        scopeLayer.pixelFormat = .rgba16Float
        scopeLayer.framebufferOnly = false
        scopeLayer.drawableSize = CGSize(width: 256, height: 136)

        let accumCmd = try XCTUnwrap(queue.makeCommandBuffer())
        let spc = renderer.waveformEngine.encodeAccumulate(
            commandBuffer: accumCmd,
            gradedTexture: graded,
            outputColorSpace: .rec709
        )
        accumCmd.commit()
        accumCmd.waitUntilCompleted()

        for mode in WaveformDisplayMode.allCases {
            let drawable = try XCTUnwrap(scopeLayer.nextDrawable())
            let dispCmd = try XCTUnwrap(queue.makeCommandBuffer())
            renderer.waveformEngine.encodeDisplay(
                commandBuffer: dispCmd,
                drawable: drawable,
                mode: mode,
                samplesPerColumn: spc
            )
            dispCmd.commit()
            dispCmd.waitUntilCompleted()
            XCTAssertNil(dispCmd.error)

            let scopePixels = readRGBA16FloatPixels(from: drawable.texture)
            let midY = 68
            let samplePx = scopePixels[midY * 256 + 128]
            XCTAssertGreaterThan(max(samplePx.x, max(samplePx.y, samplePx.z)), 0.12, "Expected visible trace in mode \(mode)")
        }
    }

    func testRendererLiveLayersAndClearPass() throws {
        let device = try requireMetalDevice()
        let renderer = try VideoMetalRenderer(device: device, commandQueue: device.makeCommandQueue())

        let mainLayer = CAMetalLayer()
        mainLayer.device = device
        mainLayer.pixelFormat = .rgba16Float
        mainLayer.framebufferOnly = false
        mainLayer.drawableSize = CGSize(width: 64, height: 64)

        let waveLayer = CAMetalLayer()
        waveLayer.device = device
        waveLayer.pixelFormat = .rgba16Float
        waveLayer.framebufferOnly = false
        waveLayer.drawableSize = CGSize(width: 64, height: 64)

        renderer.attachMainLayer(mainLayer, drawableSize: mainLayer.drawableSize)
        renderer.attachWaveformLayer(waveLayer, drawableSize: waveLayer.drawableSize)

        let pb = try makeBiPlanar10BitPixelBuffer(
            width: 16,
            height: 8,
            pixelFormat: kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
            matrixAttachment: kCVImageBufferYCbCrMatrix_ITU_R_709_2
        ) { _, _ in (502, 512, 512) }

        renderer.submitPixelBuffer(pb, presentationTime: CMTime(seconds: 0.5, preferredTimescale: 600))
        renderer.updateBackgroundGray(0.12)
        renderer.updateGrade(
            VideoGradeSettings(inputSpace: .canonLog3CinemaGamut, outputSpace: .displayP3, toneMapping: .softRollOff),
            lutURL: nil
        )
        renderer.clearFrameAndFlushCache()

        // Allow async renderQueue work to settle cleanly
        Thread.sleep(forTimeInterval: 0.15)
        renderer.attachMainLayer(nil, drawableSize: .zero)
        renderer.attachWaveformLayer(nil, drawableSize: .zero)
    }

    func testRendererNoOpSettersAndClearLifecycle() throws {
        let device = try requireMetalDevice()
        let renderer = try VideoMetalRenderer(device: device, commandQueue: device.makeCommandQueue())

        renderer.updateBackgroundGray(VideoMetalRenderer.defaultBackgroundGray)
        renderer.updateBackgroundGray(0.0)
        renderer.updateVideoOrientation(.upright)
        renderer.updateVideoOrientation(VideoDisplayOrientation(quarterTurns: 1, isMirrored: false))
        renderer.updateMainDrawableSize(CGSize(width: 640, height: 360))
        renderer.updateMainDrawableSize(CGSize(width: 640, height: 360))
        renderer.updateWaveformDrawableSize(CGSize(width: 260, height: 136))
        renderer.updateWaveformDrawableSize(CGSize(width: 260, height: 136))
        renderer.updateWaveformMode(.rgbParade, isVisible: true)
        renderer.updateWaveformMode(.rgbParade, isVisible: true)
        renderer.updateGrade(.default, lutURL: nil)
        renderer.renderCurrentFrame()
        renderer.clearFrameAndFlushCache()
    }

    // MARK: - Helpers

    private func requireMetalDevice() throws -> MTLDevice {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal GPU device available in test environment")
        }
        return device
    }

    private func makeIdentityCubeText(scale: Float) -> String {
        var lines = ["LUT_3D_SIZE 2"]
        for b in 0..<2 {
            for g in 0..<2 {
                for r in 0..<2 {
                    lines.append("\(Float(r) * scale) \(Float(g) * scale) \(Float(b) * scale)")
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    private func makeBiPlanar10BitPixelBuffer(
        width: Int,
        height: Int,
        pixelFormat: OSType,
        matrixAttachment: CFString?,
        pixelProvider: (Int, Int) -> (y: UInt16, cb: UInt16, cr: UInt16)
    ) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            kCVPixelBufferMetalCompatibilityKey: true
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            pixelFormat,
            attrs as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let pb = pixelBuffer else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        if let matrixAttachment {
            CVBufferSetAttachment(pb, kCVImageBufferYCbCrMatrixKey, matrixAttachment, .shouldPropagate)
        }

        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }

        let yRows = CVPixelBufferGetHeightOfPlane(pb, 0)
        let yCols = CVPixelBufferGetWidthOfPlane(pb, 0)
        let yBytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        if let yBase = CVPixelBufferGetBaseAddressOfPlane(pb, 0) {
            for y in 0..<yRows {
                let rowPtr = yBase.advanced(by: y * yBytesPerRow).assumingMemoryBound(to: UInt16.self)
                for x in 0..<yCols {
                    rowPtr[x] = pixelProvider(x, y).y << 6
                }
            }
        }

        let cRows = CVPixelBufferGetHeightOfPlane(pb, 1)
        let cCols = CVPixelBufferGetWidthOfPlane(pb, 1)
        let cBytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
        let is420 = pixelFormat == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange ||
            pixelFormat == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        if let cBase = CVPixelBufferGetBaseAddressOfPlane(pb, 1) {
            for cy in 0..<cRows {
                let rowPtr = cBase.advanced(by: cy * cBytesPerRow).assumingMemoryBound(to: UInt16.self)
                let srcY = is420 ? min(height - 1, cy * 2) : cy
                for cx in 0..<cCols {
                    let srcX = min(width - 1, cx * 2)
                    let sample = pixelProvider(srcX, srcY)
                    rowPtr[cx * 2] = sample.cb << 6
                    rowPtr[cx * 2 + 1] = sample.cr << 6
                }
            }
        }

        return pb
    }

    private func makeRGBAHalfPixelBuffer(
        width: Int,
        height: Int,
        pixelProvider: (Int, Int) -> SIMD3<Float>
    ) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            kCVPixelBufferMetalCompatibilityKey: true
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_64RGBAHalf,
            attrs as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let pb = pixelBuffer else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }

        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }

        let bytesPerRow = CVPixelBufferGetBytesPerRow(pb)
        let oneHalf = CubeLUTParser.floatToHalf(1.0)
        if let base = CVPixelBufferGetBaseAddress(pb) {
            for y in 0..<height {
                let rowPtr = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt16.self)
                for x in 0..<width {
                    let rgb = pixelProvider(x, y)
                    rowPtr[x * 4] = CubeLUTParser.floatToHalf(rgb.x)
                    rowPtr[x * 4 + 1] = CubeLUTParser.floatToHalf(rgb.y)
                    rowPtr[x * 4 + 2] = CubeLUTParser.floatToHalf(rgb.z)
                    rowPtr[x * 4 + 3] = oneHalf
                }
            }
        }
        return pb
    }

    private func readRGBA16FloatPixels(from texture: MTLTexture) -> [SIMD3<Float>] {
        let width = texture.width
        let height = texture.height
        let bytesPerRow = width * 4 * MemoryLayout<UInt16>.stride
        var raw = [UInt16](repeating: 0, count: width * height * 4)
        raw.withUnsafeMutableBytes { buf in
            if let base = buf.baseAddress {
                texture.getBytes(
                    base,
                    bytesPerRow: bytesPerRow,
                    from: MTLRegionMake2D(0, 0, width, height),
                    mipmapLevel: 0
                )
            }
        }
        var result: [SIMD3<Float>] = []
        result.reserveCapacity(width * height)
        for idx in 0..<(width * height) {
            let base = idx * 4
            result.append(SIMD3<Float>(
                halfToFloat(raw[base]),
                halfToFloat(raw[base + 1]),
                halfToFloat(raw[base + 2])
            ))
        }
        return result
    }

    private func halfToFloat(_ bits: UInt16) -> Float {
        let sign = UInt32(bits & 0x8000) << 16
        let exp = Int((bits >> 10) & 0x1F)
        let mant = UInt32(bits & 0x03FF)
        if exp == 0 {
            if mant == 0 {
                return Float(bitPattern: sign)
            }
            var m = mant
            var e = -14
            while (m & 0x0400) == 0 {
                m <<= 1
                e -= 1
            }
            m &= 0x03FF
            let fExp = UInt32(e + 127) << 23
            return Float(bitPattern: sign | fExp | (m << 13))
        }
        if exp == 0x1F {
            let fExp: UInt32 = 0xFF << 23
            return Float(bitPattern: sign | fExp | (mant << 13))
        }
        let fExp = UInt32(exp - 15 + 127) << 23
        return Float(bitPattern: sign | fExp | (mant << 13))
    }
}
