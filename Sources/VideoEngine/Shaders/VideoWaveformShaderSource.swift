import Foundation

/// Runtime-compiled MSL source for the zero-CPU-readback GPU waveform compute & display passes.
public enum VideoWaveformShaderSource {
    public static let accumulateKernelName = "waveform_accumulate_kernel"
    public static let accumulateFallbackKernelName = "waveform_accumulate_fallback_kernel"
    public static let displayVertexName = "waveform_display_vertex"
    public static let displayFragmentName = "waveform_display_fragment"

    public static let source: String = """
    #include <metal_stdlib>
    using namespace metal;

    struct WaveformAccumulateUniforms {
        uint binWidth;
        uint binHeight;
        uint samplesPerBinX;
        uint strideY;
        float4 lumaWeights; // (kr, kg, kb, 0)
    };

    struct WaveformDisplayUniforms {
        uint binWidth;
        uint binHeight;
        uint mode;
        uint pad0;
        float samplesPerColumn;
        float traceGain;
        float viewportWidth;
        float viewportHeight;
    };

    /// Fast-path for default 256-bin height: 1 threadgroup per bin column using 4 KiB on-chip SRAM atomics.
    kernel void waveform_accumulate_kernel(
        texture2d<float, access::read> gradedTex [[texture(0)]],
        device uint *bins [[buffer(0)]],
        constant WaveformAccumulateUniforms& u [[buffer(1)]],
        uint3 tgid [[threadgroup_position_in_grid]],
        uint tid [[thread_index_in_threadgroup]]
    ) {
        uint col = tgid.x;
        if (col >= u.binWidth) {
            return;
        }

        threadgroup atomic_uint colBins[256 * 4];
        uint tgBase = tid * 4u;
        atomic_store_explicit(&colBins[tgBase], 0u, memory_order_relaxed);
        atomic_store_explicit(&colBins[tgBase + 1u], 0u, memory_order_relaxed);
        atomic_store_explicit(&colBins[tgBase + 2u], 0u, memory_order_relaxed);
        atomic_store_explicit(&colBins[tgBase + 3u], 0u, memory_order_relaxed);
        threadgroup_barrier(mem_flags::mem_threadgroup);

        uint texW = gradedTex.get_width();
        uint texH = gradedTex.get_height();
        if (texW > 0u && texH > 0u) {
            uint strideY = max(1u, u.strideY);
            uint sampleCountY = (texH + strideY - 1u) / strideY;
            uint samplesX = max(1u, u.samplesPerBinX);
            for (uint yIdx = tid; yIdx < sampleCountY; yIdx += 256u) {
                uint y = min(texH - 1u, yIdx * strideY);
                for (uint s = 0u; s < samplesX; ++s) {
                    float fx = (float(col) + (float(s) + 0.5f) / float(samplesX)) / float(u.binWidth);
                    uint x = min(texW - 1u, uint(fx * float(texW)));
                    float3 rgb = gradedTex.read(uint2(x, y)).rgb;
                    float luma = dot(rgb, u.lumaWeights.xyz);
                    float vals[4] = { rgb.r, rgb.g, rgb.b, luma };
                    for (uint ch = 0u; ch < 4u; ++ch) {
                        uint row = uint(clamp(vals[ch], 0.0f, 1.0f) * 255.0f + 0.5f);
                        atomic_fetch_add_explicit(&colBins[row * 4u + ch], 1u, memory_order_relaxed);
                    }
                }
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        uint outBase = (tid * u.binWidth + col) * 4u;
        bins[outBase]      = atomic_load_explicit(&colBins[tgBase], memory_order_relaxed);
        bins[outBase + 1u] = atomic_load_explicit(&colBins[tgBase + 1u], memory_order_relaxed);
        bins[outBase + 2u] = atomic_load_explicit(&colBins[tgBase + 2u], memory_order_relaxed);
        bins[outBase + 3u] = atomic_load_explicit(&colBins[tgBase + 3u], memory_order_relaxed);
    }

    /// Fallback kernel for non-256 `binHeight` configurations (paired with blit buffer zero-clear).
    kernel void waveform_accumulate_fallback_kernel(
        texture2d<float, access::read> gradedTex [[texture(0)]],
        device atomic_uint *bins [[buffer(0)]],
        constant WaveformAccumulateUniforms& u [[buffer(1)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        uint col = gid.x;
        uint yIdx = gid.y;
        uint texW = gradedTex.get_width();
        uint texH = gradedTex.get_height();
        if (col >= u.binWidth || texW == 0u || texH == 0u) {
            return;
        }
        uint strideY = max(1u, u.strideY);
        uint y = yIdx * strideY;
        if (y >= texH) {
            return;
        }
        uint samplesX = max(1u, u.samplesPerBinX);
        float maxRow = float(max(int(u.binHeight) - 1, 1));
        for (uint s = 0u; s < samplesX; ++s) {
            float fx = (float(col) + (float(s) + 0.5f) / float(samplesX)) / float(u.binWidth);
            uint x = min(texW - 1u, uint(fx * float(texW)));
            float3 rgb = gradedTex.read(uint2(x, y)).rgb;
            float luma = dot(rgb, u.lumaWeights.xyz);
            float vals[4] = { rgb.r, rgb.g, rgb.b, luma };
            for (uint ch = 0u; ch < 4u; ++ch) {
                uint row = uint(clamp(vals[ch], 0.0f, 1.0f) * maxRow + 0.5f);
                uint idx = (row * u.binWidth + col) * 4u + ch;
                atomic_fetch_add_explicit(&bins[idx], 1u, memory_order_relaxed);
            }
        }
    }

    struct WaveformVertexOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex WaveformVertexOut waveform_display_vertex(uint vid [[vertex_id]]) {
        float2 positions[3] = {
            float2(-1.0f, -1.0f),
            float2(3.0f, -1.0f),
            float2(-1.0f, 3.0f)
        };
        float2 uvs[3] = {
            float2(0.0f, 0.0f),
            float2(2.0f, 0.0f),
            float2(0.0f, 2.0f)
        };
        WaveformVertexOut out;
        out.position = float4(positions[vid], 0.0f, 1.0f);
        out.uv = uvs[vid];
        return out;
    }

    inline float waveformTraceIntensity(uint count, float samplesPerColumn, float traceGain) {
        if (count == 0u) {
            return 0.0f;
        }
        float norm = (float(count) * traceGain) / max(samplesPerColumn, 1.0f);
        float response = clamp(log2(1.0f + norm) / log2(1.0f + max(traceGain, 1.0f)), 0.0f, 1.0f);
        return max(0.14f, pow(response, 0.72f));
    }

    fragment half4 waveform_display_fragment(
        WaveformVertexOut in [[stage_in]],
        device const uint *bins [[buffer(0)]],
        constant WaveformDisplayUniforms& u [[buffer(1)]]
    ) {
        float2 uv = clamp(in.uv, 0.0f, 1.0f);
        float3 color = float3(0.055f, 0.055f, 0.062f);

        // IRE 0 / 25 / 50 / 75 / 100 horizontal graticule lines
        float vpH = max(u.viewportHeight, 1.0f);
        float vpW = max(u.viewportWidth, 1.0f);
        const float ireLevels[5] = { 0.0f, 0.25f, 0.50f, 0.75f, 1.0f };
        for (int i = 0; i < 5; ++i) {
            float distPx = abs(uv.y - ireLevels[i]) * (vpH - 1.0f);
            if (distPx < 0.75f) {
                float strength = (i == 0 || i == 2 || i == 4) ? 0.22f : 0.14f;
                color = max(color, float3(strength, strength, strength + 0.02f));
            }
        }

        // Parade third dividers
        if (u.mode == 2u) {
            float d1 = abs(uv.x - (1.0f / 3.0f)) * vpW;
            float d2 = abs(uv.x - (2.0f / 3.0f)) * vpW;
            if (min(d1, d2) < 0.75f) {
                color = max(color, float3(0.16f, 0.16f, 0.18f));
            }
        }

        float maxY = float(max(int(u.binHeight) - 1, 1));
        float maxX = float(max(int(u.binWidth) - 1, 1));
        float halfPixel = 0.5f / vpH;
        uint yBin0 = min(u.binHeight - 1u, uint(clamp(uv.y - halfPixel, 0.0f, 1.0f) * maxY));
        uint yBin1 = min(u.binHeight - 1u, uint(clamp(uv.y + halfPixel, 0.0f, 1.0f) * maxY + 0.5f));

        if (u.mode == 0u) {
            // Luma waveform
            uint binX = min(u.binWidth - 1u, uint(uv.x * maxX + 0.5f));
            uint maxCount = 0u;
            for (uint by = yBin0; by <= yBin1; ++by) {
                maxCount = max(maxCount, bins[(by * u.binWidth + binX) * 4u + 3u]);
            }
            float intensity = waveformTraceIntensity(maxCount, u.samplesPerColumn, u.traceGain);
            color += float3(0.45f, 0.95f, 0.62f) * intensity;
        } else if (u.mode == 1u) {
            // RGB Overlay
            uint binX = min(u.binWidth - 1u, uint(uv.x * maxX + 0.5f));
            uint maxR = 0u;
            uint maxG = 0u;
            uint maxB = 0u;
            for (uint by = yBin0; by <= yBin1; ++by) {
                uint base = (by * u.binWidth + binX) * 4u;
                maxR = max(maxR, bins[base]);
                maxG = max(maxG, bins[base + 1u]);
                maxB = max(maxB, bins[base + 2u]);
            }
            float rI = waveformTraceIntensity(maxR, u.samplesPerColumn, u.traceGain);
            float gI = waveformTraceIntensity(maxG, u.samplesPerColumn, u.traceGain);
            float bI = waveformTraceIntensity(maxB, u.samplesPerColumn, u.traceGain);
            color += float3(rI, gI, bI);
        } else {
            // RGB Parade
            float scaled = uv.x * 3.0f;
            uint ch = min(2u, uint(floor(scaled)));
            float localX = clamp(scaled - float(ch), 0.0f, 1.0f);
            uint binX = min(u.binWidth - 1u, uint(localX * maxX + 0.5f));
            uint maxCount = 0u;
            for (uint by = yBin0; by <= yBin1; ++by) {
                maxCount = max(maxCount, bins[(by * u.binWidth + binX) * 4u + ch]);
            }
            float intensity = waveformTraceIntensity(maxCount, u.samplesPerColumn, u.traceGain);
            if (ch == 0u) {
                color += float3(1.0f, 0.28f, 0.25f) * intensity;
            } else if (ch == 1u) {
                color += float3(0.25f, 0.95f, 0.38f) * intensity;
            } else {
                color += float3(0.28f, 0.55f, 1.0f) * intensity;
            }
        }

        return half4(half3(color), 1.0h);
    }
    """
}
