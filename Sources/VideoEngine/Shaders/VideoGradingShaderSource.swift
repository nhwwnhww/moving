import Foundation

/// Runtime-compiled MSL source for the 10-bit+ video grading and viewport presentation passes.
public enum VideoGradingShaderSource {
    public static let gradeKernelName = "video_grade_kernel"
    public static let displayVertexName = "video_display_vertex"
    public static let displayFragmentName = "video_display_fragment"

    public static let source: String = """
    #include <metal_stdlib>
    using namespace metal;

    constant uint FLAG_INPUT_IS_RGBA       = 1u << 0;
    constant uint FLAG_BYPASS_CST          = 1u << 1;
    constant uint FLAG_INPUT_IS_CLOG3      = 1u << 2;
    constant uint FLAG_OUTPUT_IS_P3        = 1u << 3;
    constant uint FLAG_SOFT_ROLLOFF        = 1u << 4;
    constant uint FLAG_HAS_LUT             = 1u << 5;
    constant uint FLAG_LUT_AT_CAMERA_INPUT = 1u << 6;
    constant uint FLAG_LUT_TETRAHEDRAL     = 1u << 7;
    constant uint FLAG_HAS_PRIMARY_GRADE   = 1u << 8;

    struct GradingUniforms {
        float3x3 ycbcrToRGB;
        float3x3 gamutMatrix;
        float4 ycbcrParams0;        // (codeScale, lumaOffset, lumaRange, chromaOffset)
        float4 ycbcrParams1;        // (chromaRange, legalToCodeScale, legalToCodeOffset, lutIntensity)
        float4 lutDomainMinAndSize; // (domainMin.r, domainMin.g, domainMin.b, lutDimension)
        float4 lutDomainMax;        // (domainMax.r, domainMax.g, domainMax.b, unused)
        uint flags;
        uint rotationQuarterTurns;
        uint isMirrored;
        uint pad0;
        float4 primaryBasic0;       // (exposureEV, contrastNorm, highlightsNorm, shadowsNorm)
        float4 primaryBasic1;       // (tempNorm, tintNorm, saturationScale, unused)
        float4 primaryLift;         // (r, g, b, master)
        float4 primaryGamma;        // (r, g, b, master)
        float4 primaryGain;         // (r, g, b, master)
        float4 cropRect;            // (minX, minY, width, height)
    };

    struct ViewportDisplayUniforms {
        float4 rectTransform;   // (scaleX, scaleY, offsetX, offsetY) in NDC
        float4 backgroundColor; // (r, g, b, a)
    };

    inline float canonLog3DecodeScalar(float t) {
        float x;
        if (t < 0.097465473f) {
            x = -(pow(10.0f, (0.12783901f - t) / 0.36726845f) - 1.0f) / 14.98325f;
        } else if (t <= 0.152778907f) {
            x = (t - 0.12512219f) / 1.9754798f;
        } else {
            x = (pow(10.0f, (t - 0.12240537f) / 0.36726845f) - 1.0f) / 14.98325f;
        }
        return x * 0.9f;
    }

    inline float3 canonLog3Decode(float3 t) {
        return float3(
            canonLog3DecodeScalar(t.r),
            canonLog3DecodeScalar(t.g),
            canonLog3DecodeScalar(t.b)
        );
    }

    inline float rec709InverseOETFScalar(float encoded) {
        float e = max(encoded, 0.0f);
        return (e < 0.081f) ? (e / 4.5f) : pow((e + 0.099f) / 1.099f, 1.0f / 0.45f);
    }

    inline float3 rec709InverseOETF(float3 encoded) {
        return float3(
            rec709InverseOETFScalar(encoded.r),
            rec709InverseOETFScalar(encoded.g),
            rec709InverseOETFScalar(encoded.b)
        );
    }

    inline float rec709OETFScalar(float linear) {
        float l = max(linear, 0.0f);
        return (l < 0.018f) ? (4.5f * l) : (1.099f * pow(l, 0.45f) - 0.099f);
    }

    inline float3 rec709OETF(float3 linear) {
        return float3(
            rec709OETFScalar(linear.r),
            rec709OETFScalar(linear.g),
            rec709OETFScalar(linear.b)
        );
    }

    inline float srgbEncodeScalar(float linear) {
        float l = max(linear, 0.0f);
        return (l <= 0.0031308f) ? (12.92f * l) : (1.055f * pow(l, 1.0f / 2.4f) - 0.055f);
    }

    inline float3 srgbEncode(float3 linear) {
        return float3(
            srgbEncodeScalar(linear.r),
            srgbEncodeScalar(linear.g),
            srgbEncodeScalar(linear.b)
        );
    }

    inline float softRollOffScalar(float linear) {
        float c = max(linear, 0.0f);
        if (c <= 0.75f) {
            return c;
        }
        float scaled = min((c - 0.75f) / 0.25f, 20.0f);
        return 0.75f + 0.25f * tanh(scaled);
    }

    inline float3 softRollOff(float3 linear) {
        return float3(
            softRollOffScalar(linear.r),
            softRollOffScalar(linear.g),
            softRollOffScalar(linear.b)
        );
    }

    inline float3 applyPrimaryGrade(float3 c, constant GradingUniforms& u) {
        const float3 lumaW = float3(0.2126f, 0.7152f, 0.0722f);

        c *= exp2(u.primaryBasic0.x);

        float temp = u.primaryBasic1.x;
        float tint = u.primaryBasic1.y;
        float3 wb = float3(
            exp2(temp * 0.45f + tint * 0.20f),
            exp2(-tint * 0.25f),
            exp2(-temp * 0.45f + tint * 0.20f)
        );
        wb /= max(dot(wb, lumaW), 1e-4f);
        c *= wb;

        float3 liftVec = u.primaryLift.xyz * 0.25f + float3(u.primaryLift.w * 0.20f);
        float3 gainVec = max(float3(1.0f) + u.primaryGain.xyz * 0.65f + float3(u.primaryGain.w * 0.65f), float3(0.05f));
        float3 gammaExp = exp2(-(u.primaryGamma.xyz * 0.55f + float3(u.primaryGamma.w * 0.55f)));
        c = c * gainVec + liftVec * (1.0f - clamp(c, 0.0f, 1.0f));
        c = pow(max(c, float3(0.0f)), gammaExp);

        float contrast = u.primaryBasic0.y;
        if (abs(contrast) > 1e-5f) {
            float p = exp2(contrast * 0.9f);
            c = 0.18f * pow(max(c, float3(0.0f)) / 0.18f, float3(p));
        }

        float luma = max(dot(max(c, float3(0.0f)), lumaW), 0.0f);
        float shadowW = exp(-luma / 0.18f);
        float highW = smoothstep(0.18f, 1.0f, luma);
        c *= exp2(u.primaryBasic0.w * 1.15f * shadowW + u.primaryBasic0.z * 1.15f * highW);

        float sat = max(u.primaryBasic1.z, 0.0f);
        float outLuma = dot(c, lumaW);
        c = mix(float3(outLuma), c, sat);
        return max(c, float3(0.0f));
    }

    inline float3 sampleLUTTetrahedral(
        texture3d<float, access::sample> lutTex,
        float3 uvw,
        float dim
    ) {
        float maxIdx = max(dim - 1.0f, 1.0f);
        float3 scaled = clamp(uvw, 0.0f, 1.0f) * maxIdx;
        uint maxU = uint(max(int(dim) - 1, 0));
        uint3 i0 = min(uint3(floor(scaled)), uint3(maxU));
        uint3 i1 = min(i0 + 1u, uint3(maxU));
        float3 f = scaled - float3(i0);

        float3 c000 = lutTex.read(i0).rgb;
        float3 c111 = lutTex.read(i1).rgb;

        if (f.x >= f.y && f.y >= f.z) {
            float3 c100 = lutTex.read(uint3(i1.x, i0.y, i0.z)).rgb;
            float3 c110 = lutTex.read(uint3(i1.x, i1.y, i0.z)).rgb;
            return (1.0f - f.x) * c000 + (f.x - f.y) * c100 + (f.y - f.z) * c110 + f.z * c111;
        } else if (f.x >= f.z && f.z > f.y) {
            float3 c100 = lutTex.read(uint3(i1.x, i0.y, i0.z)).rgb;
            float3 c101 = lutTex.read(uint3(i1.x, i0.y, i1.z)).rgb;
            return (1.0f - f.x) * c000 + (f.x - f.z) * c100 + (f.z - f.y) * c101 + f.y * c111;
        } else if (f.z > f.x && f.x >= f.y) {
            float3 c001 = lutTex.read(uint3(i0.x, i0.y, i1.z)).rgb;
            float3 c101 = lutTex.read(uint3(i1.x, i0.y, i1.z)).rgb;
            return (1.0f - f.z) * c000 + (f.z - f.x) * c001 + (f.x - f.y) * c101 + f.y * c111;
        } else if (f.y > f.x && f.x >= f.z) {
            float3 c010 = lutTex.read(uint3(i0.x, i1.y, i0.z)).rgb;
            float3 c110 = lutTex.read(uint3(i1.x, i1.y, i0.z)).rgb;
            return (1.0f - f.y) * c000 + (f.y - f.x) * c010 + (f.x - f.z) * c110 + f.z * c111;
        } else if (f.y >= f.z && f.z > f.x) {
            float3 c010 = lutTex.read(uint3(i0.x, i1.y, i0.z)).rgb;
            float3 c011 = lutTex.read(uint3(i0.x, i1.y, i1.z)).rgb;
            return (1.0f - f.y) * c000 + (f.y - f.z) * c010 + (f.z - f.x) * c011 + f.x * c111;
        } else {
            float3 c001 = lutTex.read(uint3(i0.x, i0.y, i1.z)).rgb;
            float3 c011 = lutTex.read(uint3(i0.x, i1.y, i1.z)).rgb;
            return (1.0f - f.z) * c000 + (f.z - f.y) * c001 + (f.y - f.x) * c011 + f.x * c111;
        }
    }

    inline float3 sampleLUT(
        texture3d<float, access::sample> lutTex,
        float3 rgb,
        constant GradingUniforms& u
    ) {
        float3 domainMin = u.lutDomainMinAndSize.xyz;
        float3 domainSpan = max(u.lutDomainMax.xyz - domainMin, float3(1e-6f));
        float3 uvw = clamp((rgb - domainMin) / domainSpan, 0.0f, 1.0f);
        float dim = max(u.lutDomainMinAndSize.w, 2.0f);

        if ((u.flags & FLAG_LUT_TETRAHEDRAL) != 0u) {
            return sampleLUTTetrahedral(lutTex, uvw, dim);
        }
        constexpr sampler lutSampler(coord::normalized, address::clamp_to_edge, filter::linear);
        float3 texCoord = (uvw * (dim - 1.0f) + 0.5f) / dim;
        return lutTex.sample(lutSampler, texCoord).rgb;
    }

    kernel void video_grade_kernel(
        texture2d<float, access::read> lumaTex [[texture(0)]],
        texture2d<float, access::sample> chromaTex [[texture(1)]],
        texture2d<float, access::write> outTex [[texture(2)]],
        texture3d<float, access::sample> lutTex [[texture(3)]],
        constant GradingUniforms& u [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        uint outW = outTex.get_width();
        uint outH = outTex.get_height();
        if (gid.x >= outW || gid.y >= outH) {
            return;
        }

        float2 ou = (float2(gid) + 0.5f) / float2(float(outW), float(outH));
        ou = clamp(u.cropRect.xy + ou * u.cropRect.zw, float2(0.0f), float2(1.0f));
        uint turns = u.rotationQuarterTurns & 3u;
        float u1 = ou.x;
        float v1 = ou.y;
        if (turns == 1u) {
            u1 = ou.y;
            v1 = 1.0f - ou.x;
        } else if (turns == 2u) {
            u1 = 1.0f - ou.x;
            v1 = 1.0f - ou.y;
        } else if (turns == 3u) {
            u1 = 1.0f - ou.y;
            v1 = ou.x;
        }
        float su = (u.isMirrored != 0u) ? (1.0f - u1) : u1;
        float sv = v1;

        uint srcW = lumaTex.get_width();
        uint srcH = lumaTex.get_height();
        float2 srcMaxCoord = float2(float(max(int(srcW) - 1, 0)), float(max(int(srcH) - 1, 0)));
        uint2 srcCoord = uint2(clamp(floor(float2(su, sv) * float2(float(srcW), float(srcH))), float2(0.0f), srcMaxCoord));

        float3 rgb;
        if ((u.flags & FLAG_INPUT_IS_RGBA) != 0u) {
            rgb = lumaTex.read(srcCoord).rgb;
        } else {
            float sY = lumaTex.read(srcCoord).r;
            constexpr sampler chromaSampler(coord::normalized, address::clamp_to_edge, filter::linear);
            float2 srcDim = float2(float(srcW), float(srcH));
            float2 chromaDim = float2(float(chromaTex.get_width()), float(chromaTex.get_height()));
            float2 lumaPos = float2(su, sv) * srcDim - 0.5f;
            float chromaU = (chromaDim.x < srcDim.x)
                ? ((lumaPos.x * 0.5f + 0.5f) / max(chromaDim.x, 1.0f))
                : su;
            float chromaV = (chromaDim.y < srcDim.y)
                ? ((lumaPos.y * 0.5f + 0.5f) / max(chromaDim.y, 1.0f))
                : sv;
            float2 sCbCr = chromaTex.sample(chromaSampler, float2(chromaU, chromaV)).rg;

            float codeScale = u.ycbcrParams0.x;
            float lumaOffset = u.ycbcrParams0.y;
            float lumaRange = max(u.ycbcrParams0.z, 1e-6f);
            float chromaOffset = u.ycbcrParams0.w;
            float chromaRange = max(u.ycbcrParams1.x, 1e-6f);

            float yNorm = (sY * codeScale - lumaOffset) / lumaRange;
            float cbNorm = (sCbCr.x * codeScale - chromaOffset) / chromaRange;
            float crNorm = (sCbCr.y * codeScale - chromaOffset) / chromaRange;
            rgb = u.ycbcrToRGB * float3(yNorm, cbNorm, crNorm);
        }

        bool hasLUT = (u.flags & FLAG_HAS_LUT) != 0u;
        bool lutAtCameraInput = (u.flags & FLAG_LUT_AT_CAMERA_INPUT) != 0u;
        bool hasPrimary = (u.flags & FLAG_HAS_PRIMARY_GRADE) != 0u;

        if (hasLUT && lutAtCameraInput) {
            float3 lutRGB = sampleLUT(lutTex, rgb, u);
            rgb = mix(rgb, lutRGB, clamp(u.ycbcrParams1.w, 0.0f, 1.0f));
            if (hasPrimary) {
                float3 linearPost = applyPrimaryGrade(rec709InverseOETF(rgb), u);
                if ((u.flags & FLAG_OUTPUT_IS_P3) != 0u) {
                    rgb = srgbEncode(linearPost);
                } else {
                    rgb = rec709OETF(linearPost);
                }
            }
        } else {
            if ((u.flags & FLAG_BYPASS_CST) == 0u) {
                float3 linearInput;
                if ((u.flags & FLAG_INPUT_IS_CLOG3) != 0u) {
                    float3 t = rgb * u.ycbcrParams1.y + float3(u.ycbcrParams1.z);
                    linearInput = canonLog3Decode(t);
                } else {
                    linearInput = rec709InverseOETF(rgb);
                }

                float3 linearOutput = max(u.gamutMatrix * linearInput, float3(0.0f));
                if (hasPrimary) {
                    linearOutput = applyPrimaryGrade(linearOutput, u);
                }
                if ((u.flags & FLAG_INPUT_IS_CLOG3) != 0u && (u.flags & FLAG_SOFT_ROLLOFF) != 0u) {
                    linearOutput = softRollOff(linearOutput);
                }

                if ((u.flags & FLAG_OUTPUT_IS_P3) != 0u) {
                    rgb = srgbEncode(linearOutput);
                } else {
                    rgb = rec709OETF(linearOutput);
                }
            }

            if (hasLUT) {
                float3 lutRGB = sampleLUT(lutTex, rgb, u);
                rgb = mix(rgb, lutRGB, clamp(u.ycbcrParams1.w, 0.0f, 1.0f));
            }
        }

        outTex.write(float4(rgb, 1.0f), gid);
    }

    struct DisplayVertexOut {
        float4 position [[position]];
        float2 texCoord;
    };

    vertex DisplayVertexOut video_display_vertex(
        uint vid [[vertex_id]],
        constant ViewportDisplayUniforms& u [[buffer(0)]]
    ) {
        float2 positions[3] = {
            float2(-1.0f, -1.0f),
            float2(3.0f, -1.0f),
            float2(-1.0f, 3.0f)
        };
        float2 ndc = positions[vid];
        float2 scale = max(u.rectTransform.xy, float2(1e-5f));
        float2 offset = u.rectTransform.zw;
        float2 norm = (ndc - offset) / scale;
        DisplayVertexOut out;
        out.position = float4(ndc, 0.0f, 1.0f);
        out.texCoord = float2(norm.x * 0.5f + 0.5f, 0.5f - norm.y * 0.5f);
        return out;
    }

    fragment half4 video_display_fragment(
        DisplayVertexOut in [[stage_in]],
        texture2d<float, access::sample> gradedTex [[texture(0)]],
        constant ViewportDisplayUniforms& u [[buffer(0)]]
    ) {
        if (in.texCoord.x < 0.0f || in.texCoord.x > 1.0f ||
            in.texCoord.y < 0.0f || in.texCoord.y > 1.0f) {
            return half4(u.backgroundColor);
        }
        constexpr sampler dispSampler(coord::normalized, address::clamp_to_edge, filter::linear);
        float4 color = gradedTex.sample(dispSampler, in.texCoord);
        return half4(half3(color.rgb), 1.0h);
    }
    """
}
