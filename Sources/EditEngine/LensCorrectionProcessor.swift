import CoreGraphics
import CoreImage
import Foundation
import Metal
import simd

/// Single-pass Metal GPU optical correction processor:
/// performs Brown-Conrady radial distortion + auto black-border scaling,
/// per-channel R/B transverse chromatic aberration removal, and radial lens vignetting compensation.
public enum LensCorrectionProcessor {
    public static func apply(
        to image: CIImage,
        parameters: ResolvedLensParameters,
        distortionAmount: Double,
        vignettingAmount: Double,
        removeChromaticAberration: Bool
    ) -> CIImage {
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite else { return image }

        let distScale = max(0.0, min(2.0, distortionAmount / 100.0))
        let vigScale = max(0.0, min(2.0, vignettingAmount / 100.0))

        let hasDistortion = distScale > 1e-4 && (abs(parameters.k1) > 1e-7 || abs(parameters.k2) > 1e-7 || abs(parameters.k3) > 1e-7)
        let hasVignette = vigScale > 1e-4 && (abs(parameters.v1) > 1e-7 || abs(parameters.v2) > 1e-7 || abs(parameters.v3) > 1e-7)
        let hasCA = removeChromaticAberration && (
            abs(parameters.caRedScale - 1.0) > 1e-7 ||
            abs(parameters.caRedK1) > 1e-7 ||
            abs(parameters.caRedK2) > 1e-7 ||
            abs(parameters.caBlueScale - 1.0) > 1e-7 ||
            abs(parameters.caBlueK1) > 1e-7 ||
            abs(parameters.caBlueK2) > 1e-7
        )

        guard hasDistortion || hasVignette || hasCA else {
            return image
        }

        let aspect = extent.width / max(1.0, extent.height)
        let autoScale = hasDistortion || hasCA
            ? parameters.computeAutoScale(distortionScale: distScale, aspectRatioWidthOverHeight: aspect)
            : 1.0

        let args: [String: Any] = [
            "fullExtent": CIVector(cgRect: extent),
            "params": parameters,
            "distScale": distScale,
            "vigScale": vigScale,
            "caEnabled": hasCA,
            "autoScale": autoScale
        ]

        return (try? LensCorrectionCIKernel.apply(
            withExtent: extent,
            inputs: [image],
            arguments: args
        )) ?? image
    }
}

private struct LensCorrectionUniforms {
    var fullOrigin: SIMD2<Float>
    var fullSize: SIMD2<Float>
    var inputOrigin: SIMD2<Float>
    var inputSize: SIMD2<Float>
    var outputOrigin: SIMD2<Float>
    var outputSize: SIMD2<Float>
    var center: SIMD2<Float>
    var focalScale: SIMD2<Float>
    var distortionK: SIMD4<Float> // k1, k2, k3, distScale
    var vignetteV: SIMD4<Float>   // v1, v2, v3, vigScale
    var caRed: SIMD4<Float>       // scale, k1, k2, caEnabled
    var caBlue: SIMD4<Float>      // scale, k1, k2, autoScale
}

private final class LensCorrectionCIKernel: CIImageProcessorKernel {
    private static let lock = NSLock()
    private static var pipelinesByDevice: [ObjectIdentifier: MTLComputePipelineState] = [:]

    override class var outputFormat: CIFormat { .RGBAh }

    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAh }

    override class func roi(
        forInput input: Int32,
        arguments: [String: Any]?,
        outputRect: CGRect
    ) -> CGRect {
        if let vec = arguments?["fullExtent"] as? CIVector {
            return vec.cgRectValue
        }
        return outputRect
    }

    override class func process(
        with inputs: [CIImageProcessorInput]?,
        arguments: [String: Any]?,
        output: CIImageProcessorOutput
    ) throws {
        guard let input = inputs?.first,
              let inTex = input.metalTexture,
              let outTex = output.metalTexture,
              let cmdBuf = output.metalCommandBuffer,
              let params = arguments?["params"] as? ResolvedLensParameters else {
            return
        }

        let pipeline = try computePipeline(for: cmdBuf.device)
        let fullRect = (arguments?["fullExtent"] as? CIVector)?.cgRectValue ?? output.region
        let distScale = Float((arguments?["distScale"] as? Double) ?? 1.0)
        let vigScale = Float((arguments?["vigScale"] as? Double) ?? 1.0)
        let caEnabled = ((arguments?["caEnabled"] as? Bool) ?? false) ? Float(1.0) : Float(0.0)
        let autoScale = Float(max(1.0, (arguments?["autoScale"] as? Double) ?? 1.0))

        let isPortrait = fullRect.width < fullRect.height
        let rawFX = Float(max(0.15, params.focalLengthX))
        let rawFY = Float(max(0.15, params.focalLengthY))
        let normX = isPortrait ? rawFY : rawFX
        let normY = isPortrait ? rawFX : rawFY

        var uniforms = LensCorrectionUniforms(
            fullOrigin: SIMD2<Float>(Float(fullRect.origin.x), Float(fullRect.origin.y)),
            fullSize: SIMD2<Float>(Float(max(1.0, fullRect.width)), Float(max(1.0, fullRect.height))),
            inputOrigin: SIMD2<Float>(Float(input.region.origin.x), Float(input.region.origin.y)),
            inputSize: SIMD2<Float>(Float(max(1.0, input.region.width)), Float(max(1.0, input.region.height))),
            outputOrigin: SIMD2<Float>(Float(output.region.origin.x), Float(output.region.origin.y)),
            outputSize: SIMD2<Float>(Float(max(1.0, output.region.width)), Float(max(1.0, output.region.height))),
            center: SIMD2<Float>(Float(params.imageXCenter), Float(1.0 - params.imageYCenter)),
            focalScale: SIMD2<Float>(normX, normY),
            distortionK: SIMD4<Float>(Float(params.k1), Float(params.k2), Float(params.k3), distScale),
            vignetteV: SIMD4<Float>(Float(params.v1), Float(params.v2), Float(params.v3), vigScale),
            caRed: SIMD4<Float>(Float(params.caRedScale), Float(params.caRedK1), Float(params.caRedK2), caEnabled),
            caBlue: SIMD4<Float>(Float(params.caBlueScale), Float(params.caBlueK1), Float(params.caBlueK2), autoScale)
        )

        guard let encoder = cmdBuf.makeComputeCommandEncoder() else { return }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(inTex, index: 0)
        encoder.setTexture(outTex, index: 1)
        encoder.setBytes(&uniforms, length: MemoryLayout<LensCorrectionUniforms>.stride, index: 0)

        let w = pipeline.threadExecutionWidth
        let h = max(1, pipeline.maxTotalThreadsPerThreadgroup / w)
        let threadsPerGroup = MTLSize(width: w, height: h, depth: 1)
        let threadsPerGrid = MTLSize(width: outTex.width, height: outTex.height, depth: 1)
        encoder.dispatchThreads(threadsPerGrid, threadsPerThreadgroup: threadsPerGroup)
        encoder.endEncoding()
    }

    private static func computePipeline(for device: MTLDevice) throws -> MTLComputePipelineState {
        let key = ObjectIdentifier(device)
        lock.lock()
        if let cached = pipelinesByDevice[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let library = try device.makeLibrary(source: metalShaderSource, options: nil)
        guard let fn = library.makeFunction(name: "lensCorrectionKernel") else {
            throw NSError(domain: "RawLab.LensCorrection", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Missing Metal function lensCorrectionKernel"
            ])
        }
        let state = try device.makeComputePipelineState(function: fn)

        lock.lock()
        pipelinesByDevice[key] = state
        lock.unlock()
        return state
    }

    private static let metalShaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct LensCorrectionUniforms {
        float2 fullOrigin;
        float2 fullSize;
        float2 inputOrigin;
        float2 inputSize;
        float2 outputOrigin;
        float2 outputSize;
        float2 center;
        float2 focalScale;
        float4 distortionK; // k1, k2, k3, distScale
        float4 vignetteV;   // v1, v2, v3, vigScale
        float4 caRed;       // scale, k1, k2, caEnabled
        float4 caBlue;      // scale, k1, k2, autoScale
    };

    inline float2 fullUVToInputTexCoord(float2 uv, constant LensCorrectionUniforms &u) {
        float2 ciPos = u.fullOrigin + uv * u.fullSize;
        float texU = (ciPos.x - u.inputOrigin.x) / u.inputSize.x;
        // Metal textures backing CIImageProcessorInput/Output have row 0 at CoreImage maxY
        float texV = (u.inputOrigin.y + u.inputSize.y - ciPos.y) / u.inputSize.y;
        return float2(texU, texV);
    }

    kernel void lensCorrectionKernel(
        texture2d<half, access::sample> inTex [[texture(0)]],
        texture2d<half, access::write> outTex [[texture(1)]],
        constant LensCorrectionUniforms &u [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) {
            return;
        }

        constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);

        float px = u.outputOrigin.x + float(gid.x) + 0.5f;
        float py = u.outputOrigin.y + u.outputSize.y - float(gid.y) - 0.5f;
        float2 uv = (float2(px, py) - u.fullOrigin) / u.fullSize;

        float autoScale = max(1.0f, u.caBlue.w);
        float2 d = (uv - u.center) / autoScale;

        float2 norm = d / max(u.focalScale, float2(0.15f));
        float r2 = dot(norm, norm);
        float r4 = r2 * r2;
        float r6 = r4 * r2;

        float distScale = u.distortionK.w;
        float distFactor = 1.0f + distScale * (
            u.distortionK.x * r2 +
            u.distortionK.y * r4 +
            u.distortionK.z * r6
        );

        float2 uvG = u.center + d * distFactor;
        float2 tcG = fullUVToInputTexCoord(uvG, u);
        half4 centerSample = inTex.sample(linearSampler, tcG);

        half3 rgb = centerSample.rgb;
        if (u.caRed.w > 0.5f) {
            float rFactor = u.caRed.x + u.caRed.y * r2 + u.caRed.z * r4;
            float bFactor = u.caBlue.x + u.caBlue.y * r2 + u.caBlue.z * r4;
            float2 tcR = fullUVToInputTexCoord(u.center + d * (distFactor * rFactor), u);
            float2 tcB = fullUVToInputTexCoord(u.center + d * (distFactor * bFactor), u);
            rgb.r = inTex.sample(linearSampler, tcR).r;
            rgb.b = inTex.sample(linearSampler, tcB).b;
        }

        float vigScale = u.vignetteV.w;
        if (vigScale > 1e-4f) {
            float poly = 1.0f + u.vignetteV.x * r2 + u.vignetteV.y * r4 + u.vignetteV.z * r6;
            float rawGain = clamp(1.0f / max(0.25f, poly), 0.25f, 4.0f);
            float gain = 1.0f + vigScale * (rawGain - 1.0f);
            rgb *= half(gain);
        }

        outTex.write(half4(rgb, centerSample.a), gid);
    }
    """
}
