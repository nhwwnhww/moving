import CoreGraphics
import CoreImage
import EditEngine
import Foundation
import RawCore
import XCTest

final class LensCorrectionTests: XCTestCase {
    private func makeTempDirectory(name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RawLabLensTests-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func readPixelSRGB(_ cgImage: CGImage, x: Int, y: Int) throws -> (r: UInt8, g: UInt8, b: UInt8) {
        let w = cgImage.width
        let h = cgImage.height
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = try XCTUnwrap(CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        let idx = (y * w + x) * 4
        return (rgba[idx], rgba[idx + 1], rgba[idx + 2])
    }

    // MARK: - XML Parsing & Interpolation Tests

    func testAdobeLCPXMLParsingAndZoomApertureInterpolation() throws {
        let lcpXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
            xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/"
            xmlns:stCamera="http://ns.adobe.com/photoshop/1.0/camera-profile">
           <photoshop:CameraProfiles>
            <rdf:Seq>
             <rdf:li rdf:parseType="Resource"
               stCamera:Make="Canon"
               stCamera:Model="Canon EOS R6 V"
               stCamera:Lens="EF24-70mm f/2.8L II USM"
               stCamera:LensPrettyName="Canon EF 24-70mm f/2.8L II USM"
               stCamera:CameraRawProfile="True"
               stCamera:FocalLength="24.0"
               stCamera:ApertureValue="2.970854">
              <stCamera:PerspectiveModel
                stCamera:FocalLengthX="0.67"
                stCamera:FocalLengthY="0.67"
                stCamera:ImageXCenter="0.5"
                stCamera:ImageYCenter="0.5"
                stCamera:RadialDistortParam1="-0.040"
                stCamera:RadialDistortParam2="0.012"
                stCamera:RadialDistortParam3="0.0" />
              <stCamera:VignetteModel
                stCamera:VignetteModelParam1="-0.60"
                stCamera:VignetteModelParam2="0.20"
                stCamera:VignetteModelParam3="0.0" />
              <stCamera:ChromaticRedGreenModel stCamera:ScaleFactor="1.0004" />
              <stCamera:ChromaticBlueGreenModel stCamera:ScaleFactor="0.9996" />
             </rdf:li>
             <rdf:li rdf:parseType="Resource">
              <stCamera:Make>Canon</stCamera:Make>
              <stCamera:Model>Canon EOS R6 V</stCamera:Model>
              <stCamera:Lens>EF24-70mm f/2.8L II USM</stCamera:Lens>
              <stCamera:LensPrettyName>Canon EF 24-70mm f/2.8L II USM</stCamera:LensPrettyName>
              <stCamera:CameraRawProfile>True</stCamera:CameraRawProfile>
              <stCamera:FocalLength>70.0</stCamera:FocalLength>
              <stCamera:ApertureValue>4.970854</stCamera:ApertureValue>
              <stCamera:PerspectiveModel>
                <stCamera:FocalLengthX>1.94</stCamera:FocalLengthX>
                <stCamera:FocalLengthY>1.94</stCamera:FocalLengthY>
                <stCamera:RadialDistortParam1>0.020</stCamera:RadialDistortParam1>
                <stCamera:RadialDistortParam2>-0.004</stCamera:RadialDistortParam2>
              </stCamera:PerspectiveModel>
              <stCamera:VignetteModel>
                <stCamera:VignetteModelParam1>-0.20</stCamera:VignetteModelParam1>
                <stCamera:VignetteModelParam2>0.04</stCamera:VignetteModelParam2>
              </stCamera:VignetteModel>
              <stCamera:ChromaticRedGreenModel stCamera:ScaleFactor="1.0001" />
              <stCamera:ChromaticBlueGreenModel stCamera:ScaleFactor="0.9999" />
             </rdf:li>
            </rdf:Seq>
           </photoshop:CameraProfiles>
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        """.data(using: .utf8)!

        let profiles = LensProfileParser.parseAdobeLCP(data: lcpXML, fileURL: URL(fileURLWithPath: "/tmp/canon_24_70.lcp"))
        XCTAssertEqual(profiles.count, 1)
        let prof = try XCTUnwrap(profiles.first)
        XCTAssertEqual(prof.source, .adobeLCP)
        XCTAssertEqual(prof.lensModel, "EF24-70mm f/2.8L II USM")
        XCTAssertEqual(prof.calibrations.count, 2)
        XCTAssertEqual(try XCTUnwrap(prof.calibrations[0].fNumber), 2.8, accuracy: 0.05)
        XCTAssertEqual(try XCTUnwrap(prof.calibrations[1].fNumber), 5.6, accuracy: 0.05)

        // Midpoint focal length 47mm should linearly interpolate between 24mm (-0.040) and 70mm (+0.020) -> -0.010
        let interp = LensProfileManager.interpolate(profile: prof, focalLength: 47.0, fNumber: 4.0)
        XCTAssertEqual(interp.k1, -0.010, accuracy: 1e-4)
        XCTAssertEqual(interp.v1, -0.40, accuracy: 1e-4)
        XCTAssertEqual(interp.caRedScale, 1.00025, accuracy: 1e-6)
        XCTAssertEqual(interp.caBlueScale, 0.99975, accuracy: 1e-6)

        // Priority test: .adobeLCP must win over built-in Lensfun profiles during EXIF auto-match
        let meta = PhotoMetadata(
            cameraMake: "Canon",
            cameraModel: "Canon EOS R6 V",
            lensModel: "EF24-70mm f/2.8L II USM",
            fNumber: 4.0,
            focalLength: 67.0
        )
        let match = try XCTUnwrap(
            LensProfileManager.shared.resolveMatch(
                for: meta,
                preferredProfileID: nil,
                supportsBuiltInRAW: false,
                usingCustomProfiles: profiles + LensProfileManager.shared.allProfiles
            )
        )
        XCTAssertEqual(match.profile.source, .adobeLCP)
        XCTAssertTrue(match.isAutoMatched)
    }

    func testLensfunXMLParsing() throws {
        let xml = """
        <lensdatabase version="1">
          <lens>
            <maker>Sigma</maker>
            <model>35mm F1.4 DG HSM</model>
            <cropfactor>1.0</cropfactor>
            <calibration>
              <distortion model="poly5" focal="35" k1="-0.022" k2="0.008" />
              <vignetting model="pa" focal="35" aperture="1.4" distance="10" k1="-0.70" k2="0.25" k3="-0.05" />
              <tca model="poly3" focal="35" vr="1.0003" vb="0.9996" />
            </calibration>
          </lens>
        </lensdatabase>
        """.data(using: .utf8)!

        let profiles = LensProfileParser.parseLensfunXML(data: xml)
        XCTAssertEqual(profiles.count, 1)
        let p = try XCTUnwrap(profiles.first)
        XCTAssertEqual(p.source, .lensfunXML)
        XCTAssertEqual(p.displayName, "Sigma 35mm F1.4 DG HSM")
        XCTAssertEqual(p.calibrations.first?.k1 ?? 0, -0.022, accuracy: 1e-5)
        XCTAssertEqual(p.calibrations.first?.v1 ?? 0, -0.70, accuracy: 1e-5)
        XCTAssertEqual(p.calibrations.first?.caRedScale ?? 0, 1.0003, accuracy: 1e-6)
    }

    func testEditSettingsBackwardCompatibilityForLensFields() throws {
        let legacyJSON = """
        {
          "version": 1,
          "lensCorrection": true,
          "exposure": -0.25
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(EditSettings.self, from: legacyJSON)
        XCTAssertTrue(decoded.lensCorrection)
        XCTAssertNil(decoded.lensProfileID)
        XCTAssertTrue(decoded.removeChromaticAberration)
        XCTAssertEqual(decoded.lensDistortionAmount, 100.0, accuracy: 1e-6)
        XCTAssertEqual(decoded.lensVignettingAmount, 100.0, accuracy: 1e-6)
    }

    // MARK: - Metal GPU Shader Verification

    func testMetalLensCorrectionVignetteDistortionAutoScaleAndCA() throws {
        let w = 128
        let h = 128
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        // Mid-gray card across entire frame + crisp bright square in center to exercise CA & borders
        ctx.setFillColor(red: 0.4, green: 0.4, blue: 0.4, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let baseCG = try XCTUnwrap(ctx.makeImage())
        let baseCI = CIImage(cgImage: baseCG)

        // 1. Pincushion/positive k1 + negative v1 vignetting -> corners must NOT go black (autoScale) and must brighten
        let params = ResolvedLensParameters(
            focalLengthX: 0.6,
            focalLengthY: 0.6,
            imageXCenter: 0.5,
            imageYCenter: 0.5,
            k1: 0.12,
            k2: 0.0,
            k3: 0.0,
            v1: -0.55,
            v2: 0.0,
            v3: 0.0,
            caRedScale: 1.0, caRedK1: 0.0, caRedK2: 0.0,
            caBlueScale: 1.0, caBlueK1: 0.0, caBlueK2: 0.0
        )

        let correctedCI = LensCorrectionProcessor.apply(
            to: baseCI,
            parameters: params,
            distortionAmount: 100.0,
            vignettingAmount: 100.0,
            removeChromaticAberration: false
        )
        let correctedCG = try XCTUnwrap(RenderContext.shared.makeCGImage(correctedCI))

        let centerPx = try readPixelSRGB(correctedCG, x: w / 2, y: h / 2)
        let cornerPx = try readPixelSRGB(correctedCG, x: 4, y: 4)
        XCTAssertGreaterThan(Int(cornerPx.r), Int(centerPx.r) + 15, "Optical vignette compensation should brighten corners relative to center")
        XCTAssertGreaterThan(Int(cornerPx.r), 80, "Auto-scale must prevent black borders at corners")

        // 2. Chromatic aberration channel shift along a high-contrast vertical boundary off-center
        let caCtx = try XCTUnwrap(CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        caCtx.setFillColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1.0)
        caCtx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // Crisp white stripe ending cleanly at x = 28 (near left edge where radial displacement is strong)
        caCtx.setFillColor(red: 0.9, green: 0.9, blue: 0.9, alpha: 1.0)
        caCtx.fill(CGRect(x: 0, y: 0, width: 28, height: h))
        let edgeCI = CIImage(cgImage: try XCTUnwrap(caCtx.makeImage()))

        let caParams = ResolvedLensParameters(
            focalLengthX: 0.7,
            focalLengthY: 0.7,
            imageXCenter: 0.5,
            imageYCenter: 0.5,
            k1: 0, k2: 0, k3: 0,
            v1: 0, v2: 0, v3: 0,
            caRedScale: 1.04, caRedK1: 0, caRedK2: 0,
            caBlueScale: 0.96, caBlueK1: 0, caBlueK2: 0
        )
        let caFixedCI = LensCorrectionProcessor.apply(
            to: edgeCI,
            parameters: caParams,
            distortionAmount: 100.0,
            vignettingAmount: 100.0,
            removeChromaticAberration: true
        )
        let caFixedCG = try XCTUnwrap(RenderContext.shared.makeCGImage(caFixedCI))
        // Just inside the 0..<28 white strip: uvR stays in white (0.9) while uvB shifts toward center into dark (0.1)
        let edgePx = try readPixelSRGB(caFixedCG, x: 27, y: h / 2)
        // With radial R/B differential scaling, R and B at the edge must diverge significantly instead of remaining equal
        XCTAssertGreaterThan(abs(Int(edgePx.r) - Int(edgePx.b)), 15, "CA removal should radially shift R vs B at high-contrast off-axis edges")
    }

    func testMetalLensCorrectionTileAndOrientationConsistency() throws {
        // Verify CIImageProcessorKernel metalTexture coordinates match partial viewport tiles with zero Y-flip!
        let w = 100
        let h = 100
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        // CoreImage/CGContext raw bitmap: y in [0, h/2) is BOTTOM (blue), y in [h/2, h) is TOP (red)
        ctx.setFillColor(red: 0.1, green: 0.15, blue: 0.9, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h / 2))
        ctx.setFillColor(red: 0.9, green: 0.15, blue: 0.1, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: h / 2, width: w, height: h / 2))

        let inputCI = CIImage(cgImage: try XCTUnwrap(ctx.makeImage()))
        let params = ResolvedLensParameters(
            focalLengthX: 0.7,
            focalLengthY: 0.7,
            imageXCenter: 0.5,
            imageYCenter: 0.5,
            k1: -0.03,
            k2: 0.01,
            k3: 0.0,
            v1: -0.25,
            v2: 0.05,
            v3: 0.0,
            caRedScale: 1.002, caRedK1: 0, caRedK2: 0,
            caBlueScale: 0.998, caBlueK1: 0, caBlueK2: 0
        )

        let corrected = LensCorrectionProcessor.apply(
            to: inputCI,
            parameters: params,
            distortionAmount: 100.0,
            vignettingAmount: 100.0,
            removeChromaticAberration: true
        )

        // Render ONLY the top half CoreImage rect (y = 50...100 -> must be pure reddish!)
        let topTileRect = CGRect(x: 0, y: 50, width: w, height: 50)
        let topTileCG = try XCTUnwrap(RenderContext.shared.makeCGImage(corrected, from: topTileRect))
        let tilePx = try readPixelSRGB(topTileCG, x: 50, y: 25)
        XCTAssertGreaterThan(Int(tilePx.r), Int(tilePx.b) + 120, "Top partial viewport tile must sample the red top half without Y-flip")
    }

    func testImportProfilesIntoWorkspaceDirectoryAndReload() throws {
        let workspace = try makeTempDirectory(name: "import-lcp")
        let sourceDir = try makeTempDirectory(name: "source-lcp")
        defer {
            try? FileManager.default.removeItem(at: workspace)
            try? FileManager.default.removeItem(at: sourceDir)
            LensProfileManager.shared.reload(from: nil)
        }

        let sampleLCP = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/"
            xmlns:stCamera="http://ns.adobe.com/photoshop/1.0/camera-profile">
           <photoshop:CameraProfiles>
            <rdf:Seq>
             <rdf:li rdf:parseType="Resource"
               stCamera:Make="Canon"
               stCamera:Lens="Test Imported 85mm f/1.4L"
               stCamera:FocalLength="85.0">
              <stCamera:PerspectiveModel stCamera:RadialDistortParam1="0.015" />
             </rdf:li>
            </rdf:Seq>
           </photoshop:CameraProfiles>
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        """.data(using: .utf8)!

        let lcpURL = sourceDir.appendingPathComponent("Test85.lcp")
        try sampleLCP.write(to: lcpURL)

        let count = try LensProfileManager.shared.importProfiles(from: [lcpURL], into: workspace)
        XCTAssertEqual(count, 1)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: LensProfileManager.profilesDirectory(in: workspace).appendingPathComponent("Test85.lcp").path
        ))
        XCTAssertTrue(LensProfileManager.shared.allProfiles.contains(where: { $0.lensModel == "Test Imported 85mm f/1.4L" }))
    }
}
