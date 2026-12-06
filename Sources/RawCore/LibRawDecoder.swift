import Foundation
import CoreImage
import CoreGraphics
import CLibRaw

enum LibRawDecoder {
    struct ProbeResult: Sendable {
        let pixelWidth: Int
        let pixelHeight: Int
        let flip: Int
        let orientation: CGImagePropertyOrientation
        let cameraMake: String?
        let cameraModel: String?
        let lensModel: String?
        let iso: Int?
        let exposureTime: Double?
        let fNumber: Double?
        let focalLength: Double?
        let captureDate: Date?
    }

    static func probe(url: URL) -> ProbeResult? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let raw = libraw_init(0) else { return nil }
        defer { libraw_close(raw) }

        let openErr = url.path.withCString { cPath in
            libraw_open_file(raw, cPath)
        }
        guard openErr == LIBRAW_SUCCESS.rawValue else { return nil }

        let sizes = raw.pointee.sizes
        let flip = Int(sizes.flip)
        var width = Int(sizes.iwidth)
        var height = Int(sizes.iheight)
        if width <= 0 || height <= 0 {
            width = Int(sizes.width)
            height = Int(sizes.height)
        }
        guard width > 0, height > 0 else { return nil }

        let orientation = orientationFromLibRawFlip(flip)
        if flip == 5 || flip == 6 || flip == 4 || flip == 7 {
            swap(&width, &height)
        }

        let make = cString(from: raw.pointee.idata.make)
        let model = cString(from: raw.pointee.idata.model)
        let lens = cString(from: raw.pointee.lens.Lens)

        let other = raw.pointee.other
        let iso = other.iso_speed > 0 ? Int(other.iso_speed.rounded()) : nil
        let exposureTime = other.shutter > 0 ? Double(other.shutter) : nil
        let fNumber = other.aperture > 0 ? Double(other.aperture) : nil
        let focalLength = other.focal_len > 0 ? Double(other.focal_len) : nil
        let captureDate = other.timestamp > 0 ? Date(timeIntervalSince1970: TimeInterval(other.timestamp)) : nil

        return ProbeResult(
            pixelWidth: width,
            pixelHeight: height,
            flip: flip,
            orientation: orientation,
            cameraMake: make,
            cameraModel: model,
            lensModel: lens,
            iso: iso,
            exposureTime: exposureTime,
            fNumber: fNumber,
            focalLength: focalLength,
            captureDate: captureDate
        )
    }

    static func decodeLinear16Bit(url: URL, halfSize: Bool) throws -> CIImage {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw RawDecodeError.fileNotFound
        }
        guard let raw = libraw_init(0) else {
            throw RawDecodeError.decodeFailed("libraw_init returned nil")
        }
        defer { libraw_close(raw) }

        let openErr = url.path.withCString { cPath in
            libraw_open_file(raw, cPath)
        }
        guard openErr == LIBRAW_SUCCESS.rawValue else {
            throw RawDecodeError.decodeFailed("libraw_open_file failed with code \(openErr)")
        }

        let unpackErr = libraw_unpack(raw)
        guard unpackErr == LIBRAW_SUCCESS.rawValue else {
            throw RawDecodeError.decodeFailed("libraw_unpack failed with code \(unpackErr)")
        }

        raw.pointee.params.output_bps = 16
        raw.pointee.params.gamm.0 = 1.0
        raw.pointee.params.gamm.1 = 1.0
        raw.pointee.params.no_auto_bright = 1
        raw.pointee.params.use_camera_wb = 1
        raw.pointee.params.use_auto_wb = 0
        raw.pointee.params.output_color = 1 // sRGB primaries (linear with gamm=(1,1))
        raw.pointee.params.half_size = halfSize ? 1 : 0
        raw.pointee.params.user_flip = -1

        let processErr = libraw_dcraw_process(raw)
        guard processErr == LIBRAW_SUCCESS.rawValue else {
            throw RawDecodeError.decodeFailed("libraw_dcraw_process failed with code \(processErr)")
        }

        var memErr: Int32 = 0
        guard let memImage = libraw_dcraw_make_mem_image(raw, &memErr) else {
            throw RawDecodeError.decodeFailed("libraw_dcraw_make_mem_image failed with code \(memErr)")
        }
        defer { libraw_dcraw_clear_mem(memImage) }

        guard memImage.pointee.type == LIBRAW_IMAGE_BITMAP,
              memImage.pointee.colors == 3,
              memImage.pointee.bits == 16 else {
            throw RawDecodeError.decodeFailed(
                "Unexpected LibRaw image format: type=\(memImage.pointee.type.rawValue) colors=\(memImage.pointee.colors) bits=\(memImage.pointee.bits)"
            )
        }

        let width = Int(memImage.pointee.width)
        let height = Int(memImage.pointee.height)
        let pixelCount = width * height
        guard width > 0, height > 0, Int(memImage.pointee.data_size) >= pixelCount * 6 else {
            throw RawDecodeError.decodeFailed("Invalid LibRaw bitmap dimensions \(width)x\(height)")
        }

        guard let dataOffset = MemoryLayout<libraw_processed_image_t>.offset(of: \libraw_processed_image_t.data) else {
            throw RawDecodeError.decodeFailed("Missing data offset in libraw_processed_image_t")
        }

        let srcBase = UnsafeRawPointer(memImage).advanced(by: dataOffset)
        var rgbaData = Data(count: pixelCount * 8)
        rgbaData.withUnsafeMutableBytes { dstRaw in
            guard let dstBase = dstRaw.baseAddress?.assumingMemoryBound(to: UInt16.self) else { return }
            let src = srcBase.bindMemory(to: UInt16.self, capacity: pixelCount * 3)
            var s = 0
            var d = 0
            for _ in 0..<pixelCount {
                dstBase[d] = src[s]
                dstBase[d + 1] = src[s + 1]
                dstBase[d + 2] = src[s + 2]
                dstBase[d + 3] = 0xFFFF
                s += 3
                d += 4
            }
        }

        let colorSpace = CGColorSpace(name: CGColorSpace.linearSRGB) ?? CGColorSpaceCreateDeviceRGB()
        var image = CIImage(
            bitmapData: rgbaData,
            bytesPerRow: width * 8,
            size: CGSize(width: width, height: height),
            format: .RGBA16,
            colorSpace: colorSpace
        )
        if image.extent.origin != .zero {
            image = image.transformed(
                by: CGAffineTransform(translationX: -image.extent.origin.x, y: -image.extent.origin.y)
            )
        }
        return image
    }

    private static func orientationFromLibRawFlip(_ flip: Int) -> CGImagePropertyOrientation {
        switch flip {
        case 3: return .down
        case 5: return .left
        case 6: return .right
        case 4: return .leftMirrored
        case 7: return .rightMirrored
        default: return .up
        }
    }

    private static func cString<T>(from tuple: T) -> String? {
        withUnsafeBytes(of: tuple) { rawBuffer in
            let bytes = rawBuffer.prefix { $0 != 0 }
            guard !bytes.isEmpty else { return nil }
            let str = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return str.isEmpty ? nil : str
        }
    }
}
