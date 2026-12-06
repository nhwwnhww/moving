import CoreGraphics
import EditEngine
import Foundation
import RawCore
import XCTest

final class CatalogStoreTests: XCTestCase {
    private func makeTempDirectory(name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("RawLabCatalogTests-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSampleCGImage(width: Int = 64, height: Int = 48) -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(red: 0.25, green: 0.55, blue: 0.85, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    func testLoadReturnsNilWhenCatalogMissing() throws {
        let workspace = try makeTempDirectory(name: "missing")
        defer { try? FileManager.default.removeItem(at: workspace) }

        XCTAssertFalse(CatalogStore.catalogExists(in: workspace))
        XCTAssertNil(try CatalogStore.load(from: workspace))
    }

    func testCatalogRoundTripAndNoOriginalFileCopied() throws {
        let workspace = try makeTempDirectory(name: "workspace")
        let photoDir = try makeTempDirectory(name: "photos")
        defer {
            try? FileManager.default.removeItem(at: workspace)
            try? FileManager.default.removeItem(at: photoDir)
        }

        let samplePhoto = photoDir.appendingPathComponent("1J5A0814.CR3")
        let dummyPayload = Data(repeating: 0xAB, count: 4096)
        try dummyPayload.write(to: samplePhoto)

        let id = UUID()
        var settings = EditSettings.default
        settings.exposure = 1.25
        settings.contrast = 20
        settings.temperature = 5400

        let meta = CatalogMetadata(
            cameraMake: "Canon",
            cameraModel: "Canon EOS R6 V",
            lensModel: "EF24-70mm f/2.8L II USM",
            iso: 100,
            exposureTime: 0.00125,
            fNumber: 4.0,
            focalLength: 67.0,
            captureDate: Date(timeIntervalSince1970: 1_794_186_030),
            pixelWidth: 4639,
            pixelHeight: 6959
        )

        let bookmark = CatalogStore.createBookmark(for: samplePhoto)
        let record = CatalogPhotoRecord(
            id: id,
            originalPath: samplePhoto.path,
            bookmarkData: bookmark,
            filename: samplePhoto.lastPathComponent,
            importedAt: Date(timeIntervalSince1970: 1_796_550_000),
            metadata: meta,
            rating: 4,
            flag: .pick,
            settings: settings
        )

        let doc = CatalogDocument(
            version: 1,
            updatedAt: Date(),
            filterState: CatalogFilterState(flagFilter: "Picked", minimumRating: 3, thumbnailSize: 220),
            activePhotoID: id,
            photos: [record]
        )

        try CatalogStore.save(doc, to: workspace)
        XCTAssertTrue(CatalogStore.catalogExists(in: workspace))

        // Verify original CR3 was NOT copied anywhere into workspace
        let enumerator = FileManager.default.enumerator(at: workspace, includingPropertiesForKeys: nil)
        var foundCR3 = false
        while let fileURL = enumerator?.nextObject() as? URL {
            if fileURL.pathExtension.lowercased() == "cr3" {
                foundCR3 = true
            }
        }
        XCTAssertFalse(foundCR3, "Original RAW file must never be copied into workspace")

        let loaded = try XCTUnwrap(try CatalogStore.load(from: workspace))
        XCTAssertEqual(loaded.version, 1)
        XCTAssertEqual(loaded.filterState, doc.filterState)
        XCTAssertEqual(loaded.activePhotoID, id)
        XCTAssertEqual(loaded.photos.count, 1)
        XCTAssertEqual(loaded.photos[0].originalPath, samplePhoto.path)
        XCTAssertEqual(loaded.photos[0].rating, 4)
        XCTAssertEqual(loaded.photos[0].flag, .pick)
        XCTAssertEqual(loaded.photos[0].settings.exposure, 1.25)
        XCTAssertEqual(loaded.photos[0].metadata?.cameraModel, "Canon EOS R6 V")
        XCTAssertEqual(loaded.photos[0].metadata?.pixelWidth, 4639)

        if let bm = loaded.photos[0].bookmarkData {
            let resolved = CatalogStore.resolveBookmark(bm)
            XCTAssertEqual(resolved?.url.standardizedFileURL.path, samplePhoto.standardizedFileURL.path)
        }
    }

    func testThumbnailCacheSaveLoadDeleteAndSurvivesMissingOriginal() throws {
        let workspace = try makeTempDirectory(name: "thumb-workspace")
        let photoDir = try makeTempDirectory(name: "thumb-photos")
        defer {
            try? FileManager.default.removeItem(at: workspace)
            try? FileManager.default.removeItem(at: photoDir)
        }

        let original = photoDir.appendingPathComponent("missing.CR3")
        try Data([0x01, 0x02]).write(to: original)

        let id = UUID()
        let record = CatalogPhotoRecord(
            id: id,
            originalPath: original.path,
            filename: "missing.CR3",
            rating: 5,
            flag: .pick,
            settings: .default
        )
        try CatalogStore.save(CatalogDocument(activePhotoID: id, photos: [record]), to: workspace)
        try CatalogStore.saveThumbnail(makeSampleCGImage(width: 80, height: 60), for: id, in: workspace)

        // Delete original file to simulate moving/deleting source photo
        try FileManager.default.removeItem(at: original)

        let loadedCatalog = try XCTUnwrap(try CatalogStore.load(from: workspace))
        XCTAssertEqual(loadedCatalog.photos.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: loadedCatalog.photos[0].originalPath))

        let cachedThumb = CatalogStore.loadThumbnail(for: id, in: workspace)
        XCTAssertNotNil(cachedThumb)
        XCTAssertEqual(cachedThumb?.width, 80)
        XCTAssertEqual(cachedThumb?.height, 60)

        CatalogStore.deleteThumbnail(for: id, in: workspace)
        XCTAssertNil(CatalogStore.loadThumbnail(for: id, in: workspace))
    }
}
