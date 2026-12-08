import CoreVideo
import EditEngine
import Foundation
import Metal

/// Maps CoreVideo `OSType` pixel buffer formats onto zero-copy Metal plane pixel formats and
/// exact quantization parameters (10-bit MSB-aligned bi-planar, 16-bit bi-planar, 10-bit packed RGBA,
/// 16-bit half RGBA, and 8-bit bi-planar fallbacks).
public struct VideoPixelFormatDescriptor: Equatable, Sendable {
    private static let fourCC_p422: OSType = 0x7034_3232 // 'p422'
    private static let fourCC_p420: OSType = 0x7034_3230 // 'p420'

    public let osType: OSType
    public let planeCount: Int
    public let lumaPixelFormat: MTLPixelFormat
    public let chromaPixelFormat: MTLPixelFormat?
    public let bitDepth: Int
    public let storageBitDepth: Int
    public let isFullRange: Bool
    public let isRGBA: Bool

    public var quantization: ColorScience.YCbCrQuantization {
        ColorScience.YCbCrQuantization.make(
            bitDepth: bitDepth,
            storageBitDepth: storageBitDepth,
            fullRange: isFullRange
        )
    }

    public init(
        osType: OSType,
        planeCount: Int,
        lumaPixelFormat: MTLPixelFormat,
        chromaPixelFormat: MTLPixelFormat?,
        bitDepth: Int,
        storageBitDepth: Int,
        isFullRange: Bool,
        isRGBA: Bool
    ) {
        self.osType = osType
        self.planeCount = planeCount
        self.lumaPixelFormat = lumaPixelFormat
        self.chromaPixelFormat = chromaPixelFormat
        self.bitDepth = bitDepth
        self.storageBitDepth = storageBitDepth
        self.isFullRange = isFullRange
        self.isRGBA = isRGBA
    }

    public static func descriptor(for pixelFormat: OSType) -> VideoPixelFormatDescriptor? {
        switch pixelFormat {
        case kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
             kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
             kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange,
             fourCC_p422,
             fourCC_p420:
            return VideoPixelFormatDescriptor(
                osType: pixelFormat,
                planeCount: 2,
                lumaPixelFormat: .r16Unorm,
                chromaPixelFormat: .rg16Unorm,
                bitDepth: 10,
                storageBitDepth: 16,
                isFullRange: false,
                isRGBA: false
            )
        case kCVPixelFormatType_422YpCbCr10BiPlanarFullRange,
             kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
             kCVPixelFormatType_444YpCbCr10BiPlanarFullRange:
            return VideoPixelFormatDescriptor(
                osType: pixelFormat,
                planeCount: 2,
                lumaPixelFormat: .r16Unorm,
                chromaPixelFormat: .rg16Unorm,
                bitDepth: 10,
                storageBitDepth: 16,
                isFullRange: true,
                isRGBA: false
            )
        case kCVPixelFormatType_422YpCbCr16BiPlanarVideoRange,
             kCVPixelFormatType_444YpCbCr16BiPlanarVideoRange:
            return VideoPixelFormatDescriptor(
                osType: pixelFormat,
                planeCount: 2,
                lumaPixelFormat: .r16Unorm,
                chromaPixelFormat: .rg16Unorm,
                bitDepth: 16,
                storageBitDepth: 16,
                isFullRange: false,
                isRGBA: false
            )
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
             kCVPixelFormatType_422YpCbCr8BiPlanarVideoRange,
             kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange:
            return VideoPixelFormatDescriptor(
                osType: pixelFormat,
                planeCount: 2,
                lumaPixelFormat: .r8Unorm,
                chromaPixelFormat: .rg8Unorm,
                bitDepth: 8,
                storageBitDepth: 8,
                isFullRange: false,
                isRGBA: false
            )
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
             kCVPixelFormatType_422YpCbCr8BiPlanarFullRange,
             kCVPixelFormatType_444YpCbCr8BiPlanarFullRange:
            return VideoPixelFormatDescriptor(
                osType: pixelFormat,
                planeCount: 2,
                lumaPixelFormat: .r8Unorm,
                chromaPixelFormat: .rg8Unorm,
                bitDepth: 8,
                storageBitDepth: 8,
                isFullRange: true,
                isRGBA: false
            )
        case kCVPixelFormatType_64RGBAHalf:
            return VideoPixelFormatDescriptor(
                osType: pixelFormat,
                planeCount: 1,
                lumaPixelFormat: .rgba16Float,
                chromaPixelFormat: nil,
                bitDepth: 16,
                storageBitDepth: 16,
                isFullRange: true,
                isRGBA: true
            )
        case kCVPixelFormatType_ARGB2101010LEPacked:
            return VideoPixelFormatDescriptor(
                osType: pixelFormat,
                planeCount: 1,
                lumaPixelFormat: .bgr10a2Unorm,
                chromaPixelFormat: nil,
                bitDepth: 10,
                storageBitDepth: 10,
                isFullRange: true,
                isRGBA: true
            )
        default:
            return nil
        }
    }

    /// Detects the YCbCr matrix from `kCVImageBufferYCbCrMatrixKey`, falling back to Rec.2020
    /// when the user selects a BT.2020 input space on an untagged buffer, or Rec.709 otherwise.
    public static func lumaCoefficients(
        for pixelBuffer: CVPixelBuffer,
        inputColorSpace: VideoInputColorSpace
    ) -> ColorScience.LumaCoefficients {
        if let attachment = CVBufferCopyAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey, nil),
           CFGetTypeID(attachment) == CFStringGetTypeID(),
           let matrixString = attachment as? String {
            let cfMatrix = matrixString as CFString
            if CFStringCompare(cfMatrix, kCVImageBufferYCbCrMatrix_ITU_R_2020, []) == .compareEqualTo {
                return ColorScience.rec2020Luma
            }
            if CFStringCompare(cfMatrix, kCVImageBufferYCbCrMatrix_ITU_R_601_4, []) == .compareEqualTo {
                return ColorScience.bt601Luma
            }
            if CFStringCompare(cfMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2, []) == .compareEqualTo {
                return ColorScience.rec709Luma
            }
        }
        switch inputColorSpace {
        case .rec2020, .canonLog3Rec2020Gamut:
            return ColorScience.rec2020Luma
        case .rec709, .canonLog3CinemaGamut, .canonLog3Rec709Gamut:
            return ColorScience.rec709Luma
        }
    }

    /// Always queries `CVPixelBufferGetWidthOfPlane` / `CVPixelBufferGetHeightOfPlane` for planar
    /// buffers (safe for odd dimensions), falling back to pixel buffer dimensions for packed formats.
    public static func planeDimensions(
        of pixelBuffer: CVPixelBuffer,
        plane: Int
    ) -> (width: Int, height: Int) {
        if CVPixelBufferGetPlaneCount(pixelBuffer) > plane {
            let w = CVPixelBufferGetWidthOfPlane(pixelBuffer, plane)
            let h = CVPixelBufferGetHeightOfPlane(pixelBuffer, plane)
            if w > 0 && h > 0 {
                return (w, h)
            }
        }
        return (CVPixelBufferGetWidth(pixelBuffer), CVPixelBufferGetHeight(pixelBuffer))
    }
}
