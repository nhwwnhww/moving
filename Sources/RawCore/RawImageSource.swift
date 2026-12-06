import Foundation
import CoreImage
import CoreGraphics

public final class RawImageSource: @unchecked Sendable {
    public let url: URL
    public let metadata: PhotoMetadata
    public let mode: DecodeMode
    public let asShotTemperature: Double?
    public let asShotTint: Double?

    public var nativeSize: CGSize {
        CGSize(width: metadata.pixelWidth, height: metadata.pixelHeight)
    }

    public init(url: URL) throws {
        self.url = url
        self.metadata = PhotoMetadata()
        self.mode = .bitmap
        self.asShotTemperature = nil
        self.asShotTint = nil
    }

    /// Upright, scene-referred (linear working space) image. Thread-safe. In non-native modes, WB/NR/sharpness fields are ignored (EditEngine handles them).
    public func makeImage(options: RawDecodeOptions) throws -> CIImage {
        throw RawDecodeError.decodeFailed("Not implemented yet")
    }

    public func embeddedPreview(maxPixelSize: Int?) -> CGImage? {
        nil
    }
}
