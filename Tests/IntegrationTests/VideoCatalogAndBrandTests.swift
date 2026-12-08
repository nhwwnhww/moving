import CoreGraphics
import EditEngine
import Foundation
import XCTest

/// Backward-compatible legacy `RawLab Data` catalog loading, `Moving Data` defaults,
/// UserDefaults key fallback invariants, and video catalog persistence tests.
final class VideoCatalogAndBrandTests: XCTestCase {
    private func makeTempDir(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MovingTests-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    func testBrandIdentityConstantsAndLegacyRawLabDataDetection() throws {
        XCTAssertEqual(BrandIdentity.displayName, "Moving")
        XCTAssertEqual(BrandIdentity.legacyDisplayName, "RawLab")
        XCTAssertEqual(BrandIdentity.defaultDataFolderName, "Moving Data")
        XCTAssertEqual(BrandIdentity.legacyDataFolderNames, ["RawLab Data"])

        let parent = try makeTempDir("brand-compat")
        // Fresh parent defaults to "Moving Data"
        XCTAssertEqual(
            BrandIdentity.preferredDataFolder(in: parent).lastPathComponent,
            "Moving Data"
        )
        XCTAssertFalse(
            BrandIdentity.isRecognizedDataFolder(parent.appendingPathComponent("Moving Data", isDirectory: true))
        )

        // Existing legacy "RawLab Data/catalog.json" is discovered seamlessly
        let legacyDir = parent.appendingPathComponent("RawLab Data", isDirectory: true)
        try CatalogStore.save(CatalogDocument(), to: legacyDir)
        XCTAssertTrue(BrandIdentity.isRecognizedDataFolder(legacyDir))
        XCTAssertEqual(
            BrandIdentity.preferredDataFolder(in: parent).lastPathComponent,
            "RawLab Data"
        )

        // If "Moving Data/catalog.json" also exists, it takes precedence
        let movingDir = parent.appendingPathComponent("Moving Data", isDirectory: true)
        try CatalogStore.save(CatalogDocument(), to: movingDir)
        XCTAssertTrue(BrandIdentity.isRecognizedDataFolder(movingDir))
        XCTAssertEqual(
            BrandIdentity.preferredDataFolder(in: parent).lastPathComponent,
            "Moving Data"
        )
    }

    func testBrandIdentityUserDefaultsFallbackKeys() {
        XCTAssertEqual(BrandIdentity.workspacePathDefaultsKey, "Moving.workspaceDirectoryPath")
        XCTAssertEqual(BrandIdentity.workspaceBookmarkDefaultsKey, "Moving.workspaceDirectoryBookmark")
        XCTAssertEqual(BrandIdentity.legacyWorkspacePathDefaultsKey, "RawLab.workspaceDirectoryPath")
        XCTAssertEqual(BrandIdentity.legacyWorkspaceBookmarkDefaultsKey, "RawLab.workspaceDirectoryBookmark")

        let suiteName = "com.moving.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
        }

        // Legacy RawLab.* path key is readable when Moving.* is absent
        defaults.set("/tmp/LegacyRawLabData", forKey: BrandIdentity.legacyWorkspacePathDefaultsKey)
        let resolvedLegacy = defaults.string(forKey: BrandIdentity.workspacePathDefaultsKey)
            ?? defaults.string(forKey: BrandIdentity.legacyWorkspacePathDefaultsKey)
        XCTAssertEqual(resolvedLegacy, "/tmp/LegacyRawLabData")

        // Once Moving.* is written, it supersedes RawLab.*
        defaults.set("/tmp/NewMovingData", forKey: BrandIdentity.workspacePathDefaultsKey)
        let resolvedCurrent = defaults.string(forKey: BrandIdentity.workspacePathDefaultsKey)
            ?? defaults.string(forKey: BrandIdentity.legacyWorkspacePathDefaultsKey)
        XCTAssertEqual(resolvedCurrent, "/tmp/NewMovingData")
    }

    func testLegacyV1CatalogWithoutVideosDecodesCleanly() throws {
        let photoID = UUID()
        let legacyJSON = """
        {
          "activePhotoID": "\(photoID.uuidString)",
          "filterState": {
            "flagFilter": "Picked",
            "minimumRating": 3,
            "thumbnailSize": 220
          },
          "photos": [
            {
              "filename": "IMG_0001.CR3",
              "flag": "pick",
              "id": "\(photoID.uuidString)",
              "importedAt": "2026-01-01T00:00:00Z",
              "originalPath": "/Volumes/Photos/IMG_0001.CR3",
              "rating": 4,
              "settings": {}
            }
          ],
          "updatedAt": "2026-01-01T00:00:00Z",
          "version": 1
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let doc = try decoder.decode(CatalogDocument.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(doc.version, 1)
        XCTAssertEqual(doc.activePhotoID, photoID)
        XCTAssertEqual(doc.photos.count, 1)
        XCTAssertEqual(doc.filterState.flagFilter, "Picked")
        XCTAssertEqual(doc.filterState.minimumRating, 3)
        XCTAssertTrue(doc.videos.isEmpty)
        XCTAssertNil(doc.activeVideoID)
        XCTAssertEqual(doc.mediaMode, .photo)
    }

    func testLegacyRawLabDataFolderOpensAndPersistsVideosInPlace() throws {
        let parent = try makeTempDir("legacy-inplace")
        let legacyWorkspace = parent.appendingPathComponent("RawLab Data", isDirectory: true)
        let photoID = UUID()
        let fixedDate = Date(timeIntervalSince1970: 1_760_000_100)
        let photoRecord = CatalogPhotoRecord(
            id: photoID,
            originalPath: "/Volumes/Shoot/IMG_0100.CR3",
            filename: "IMG_0100.CR3",
            importedAt: fixedDate,
            rating: 5,
            flag: .pick
        )
        try CatalogStore.save(
            CatalogDocument(activePhotoID: photoID, photos: [photoRecord]),
            to: legacyWorkspace
        )

        let detectedDir = BrandIdentity.preferredDataFolder(in: parent)
        XCTAssertEqual(detectedDir.standardizedFileURL, legacyWorkspace.standardizedFileURL)

        var loaded = try XCTUnwrap(try CatalogStore.load(from: detectedDir))
        XCTAssertEqual(loaded.photos.count, 1)
        XCTAssertTrue(loaded.videos.isEmpty)
        XCTAssertEqual(loaded.mediaMode, .photo)

        let clipID = UUID()
        let clipRecord = CatalogVideoRecord(
            id: clipID,
            originalPath: "/Volumes/Shoot/MVI_0200.MP4",
            filename: "MVI_0200.MP4",
            importedAt: fixedDate,
            grade: VideoGradeSettings(inputSpace: .canonLog3CinemaGamut, outputSpace: .displayP3)
        )
        loaded.videos.append(clipRecord)
        loaded.activeVideoID = clipID
        loaded.mediaMode = .video
        try CatalogStore.save(loaded, to: detectedDir)

        let reloaded = try XCTUnwrap(try CatalogStore.load(from: detectedDir))
        XCTAssertEqual(reloaded.photos, [photoRecord])
        XCTAssertEqual(reloaded.videos, [clipRecord])
        XCTAssertEqual(reloaded.activeVideoID, clipID)
        XCTAssertEqual(reloaded.mediaMode, .video)
    }

    func testCatalogDocumentRoundTripsVideosGradesAndPosterThumbnails() throws {
        let workspace = try makeTempDir("video-roundtrip")
        let clipID = UUID()
        let record = CatalogVideoRecord(
            id: clipID,
            originalPath: "/Volumes/Media/MVI_0001.MP4",
            filename: "MVI_0001.MP4",
            importedAt: Date(timeIntervalSince1970: 1_760_000_000),
            metadata: VideoAssetMetadata(
                durationSeconds: 12.5,
                nominalFrameRate: 23.976,
                minFrameDuration: VideoTimecode(value: 1001, timescale: 24000),
                pixelWidth: 3840,
                pixelHeight: 2160,
                codecFourCC: "hvc1",
                codecDisplayName: "HEVC",
                bitDepth: 10,
                chromaSubsampling: .yuv422,
                isFullRange: false,
                colorPrimaries: "ITU_R_2020",
                cameraMake: "Canon",
                cameraModel: "Canon EOS R6 V",
                hasAudio: true,
                fileSizeBytes: 123_456_789,
                logProfileHint: .canonLog3Probable
            ),
            rating: 4,
            flag: .pick,
            grade: VideoGradeSettings(
                inputSpace: .canonLog3CinemaGamut,
                outputSpace: .displayP3,
                toneMapping: .softRollOff,
                lut: VideoLUTReference(originalPath: "/Volumes/LUTs/Canon_CLog3_Rec709.cube"),
                lutIntensity: 0.75,
                lutPlacement: .outputLook,
                lutInterpolation: .tetrahedral
            ),
            range: VideoClipRange(
                inPoint: VideoTimecode(value: 600, timescale: 600),
                outPoint: VideoTimecode(value: 6000, timescale: 600)
            )
        )

        let doc = CatalogDocument(
            videos: [record],
            activeVideoID: clipID,
            mediaMode: .video
        )
        try CatalogStore.save(doc, to: workspace)

        // Path-only indexing: no video file copied into workspace
        let workspaceItems = try FileManager.default.contentsOfDirectory(at: workspace, includingPropertiesForKeys: nil)
        XCTAssertFalse(workspaceItems.contains { $0.pathExtension.lowercased() == "mp4" })

        let loaded = try XCTUnwrap(try CatalogStore.load(from: workspace))
        XCTAssertEqual(loaded.mediaMode, .video)
        XCTAssertEqual(loaded.activeVideoID, clipID)
        XCTAssertEqual(loaded.videos, [record])

        // Poster thumbnail persistence shares CatalogStore thumbnail cache
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(
            CGContext(
                data: nil,
                width: 32,
                height: 18,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        ctx.setFillColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 18))
        let poster = try XCTUnwrap(ctx.makeImage())

        try CatalogStore.saveThumbnail(poster, for: clipID, in: workspace)
        XCTAssertNotNil(CatalogStore.loadThumbnail(for: clipID, in: workspace))
        CatalogStore.deleteThumbnail(for: clipID, in: workspace)
        XCTAssertNil(CatalogStore.loadThumbnail(for: clipID, in: workspace))
    }

    func testCatalogVideoRecordDecodesWithMissingOptionalFields() throws {
        let clipID = UUID()
        let minimalJSON = """
        {
          "filename": "C0001.MP4",
          "id": "\(clipID.uuidString)",
          "importedAt": "2026-06-01T12:00:00Z",
          "originalPath": "/Volumes/Card/C0001.MP4"
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let record = try decoder.decode(CatalogVideoRecord.self, from: Data(minimalJSON.utf8))
        XCTAssertEqual(record.id, clipID)
        XCTAssertEqual(record.rating, 0)
        XCTAssertEqual(record.flag, .none)
        XCTAssertEqual(record.grade, .default)
        XCTAssertEqual(record.range, .full)
        XCTAssertNil(record.metadata)
        XCTAssertNil(record.bookmarkData)
    }

    func testVideoGradeSettingsClampingAndModelInvariants() {
        XCTAssertTrue(VideoGradeSettings.default.isDefault)

        let clampedLow = VideoGradeSettings(lutIntensity: -0.5)
        XCTAssertEqual(clampedLow.lutIntensity, 0.0)

        let clampedHigh = VideoGradeSettings(lutIntensity: 2.5)
        XCTAssertEqual(clampedHigh.lutIntensity, 1.0)

        let clampedNaN = VideoGradeSettings(lutIntensity: .nan)
        XCTAssertEqual(clampedNaN.lutIntensity, VideoGradeSettings.defaultLUTIntensity)

        XCTAssertFalse(VideoInputColorSpace.rec709.isLog)
        XCTAssertFalse(VideoInputColorSpace.rec2020.isLog)
        XCTAssertTrue(VideoInputColorSpace.canonLog3CinemaGamut.isLog)
        XCTAssertTrue(VideoInputColorSpace.canonLog3Rec2020Gamut.isLog)
        XCTAssertTrue(VideoInputColorSpace.canonLog3Rec709Gamut.isLog)

        let lutRef = VideoLUTReference(originalPath: "/Users/test/LUTs/Kodak2383.cube")
        XCTAssertEqual(lutRef.displayName, "Kodak2383")

        XCTAssertNil(LogProfileHint.none.badgeText)
        XCTAssertEqual(LogProfileHint.canonLog3Probable.badgeText, "C-Log3?")
        XCTAssertEqual(LogProfileHint.canonLog3Confirmed.badgeText, "C-Log3")
    }
}
