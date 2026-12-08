import EditEngine
import Foundation
import Metal
import QuartzCore

/// Zero-CPU-readback GPU Waveform Scope engine.
/// Accumulates column-wise R/G/B/Luma histograms into a GPU-private buffer directly from the
/// `.rgba16Float` graded texture using 1-threadgroup-per-column SRAM atomics and renders into
/// the compact scope drawable.
public final class VideoWaveformEngine: @unchecked Sendable {
    private static let fastPathBinHeight = 256
    private static let channelCount = 4

    public let configuration: WaveformConfiguration
    public let binsBuffer: MTLBuffer
    private let shaderLibrary: VideoShaderLibrary

    public init(
        device: MTLDevice,
        shaderLibrary: VideoShaderLibrary,
        configuration: WaveformConfiguration = WaveformConfiguration()
    ) throws {
        self.configuration = configuration
        self.shaderLibrary = shaderLibrary
        let byteLength = max(1, configuration.binWidth) *
            max(1, configuration.binHeight) *
            Self.channelCount *
            MemoryLayout<UInt32>.stride
        guard let buffer = device.makeBuffer(length: byteLength, options: [.storageModePrivate]) else {
            throw VideoEngineError.pipelineCreationFailed("Unable to allocate GPU waveform bins buffer.")
        }
        buffer.label = "Moving.WaveformBins"
        self.binsBuffer = buffer
    }

    /// Clears the GPU histogram bins buffer to zero (used when rendering the empty graticule state).
    public func encodeClearBins(commandBuffer: MTLCommandBuffer) {
        guard let blit = commandBuffer.makeBlitCommandEncoder() else { return }
        blit.label = "Moving.WaveformClear"
        blit.fill(buffer: binsBuffer, range: 0..<binsBuffer.length, value: 0)
        blit.endEncoding()
    }

    /// Encodes GPU waveform accumulation into `commandBuffer` from upright `gradedTexture`.
    /// Returns the `samplesPerColumn` normalization factor used by the display pass.
    @discardableResult
    public func encodeAccumulate(
        commandBuffer: MTLCommandBuffer,
        gradedTexture: MTLTexture,
        outputColorSpace: VideoOutputColorSpace
    ) -> Float {
        let texW = gradedTexture.width
        let texH = gradedTexture.height
        guard texW > 0, texH > 0, configuration.binWidth > 0, configuration.binHeight > 0 else {
            encodeClearBins(commandBuffer: commandBuffer)
            return 1.0
        }

        let samplesPerBinX = UInt32(texW >= configuration.binWidth * 2 ? 2 : 1)
        let maxRows = max(1, configuration.maxSampleRows)
        let strideY = UInt32(max(1, (texH + maxRows - 1) / maxRows))
        let sampleCountY = (texH + Int(strideY) - 1) / Int(strideY)
        let samplesPerColumn = Float(Int(samplesPerBinX) * sampleCountY)

        let luma = ColorScience.lumaCoefficients(for: outputColorSpace)
        var uniforms = WaveformAccumulateUniforms(
            binWidth: UInt32(configuration.binWidth),
            binHeight: UInt32(configuration.binHeight),
            samplesPerBinX: samplesPerBinX,
            strideY: strideY,
            lumaWeights: SIMD4<Float>(Float(luma.kr), Float(luma.kg), Float(luma.kb), 0)
        )

        let useFastSRAMPath = configuration.binHeight == Self.fastPathBinHeight &&
            shaderLibrary.waveformAccumulatePipeline.maxTotalThreadsPerThreadgroup >= Self.fastPathBinHeight

        if useFastSRAMPath {
            guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
                return samplesPerColumn
            }
            encoder.label = "Moving.WaveformAccumulateSRAM"
            encoder.setComputePipelineState(shaderLibrary.waveformAccumulatePipeline)
            encoder.setTexture(gradedTexture, index: 0)
            encoder.setBuffer(binsBuffer, offset: 0, index: 0)
            encoder.setBytes(&uniforms, length: MemoryLayout<WaveformAccumulateUniforms>.stride, index: 1)
            let threadgroups = MTLSize(width: configuration.binWidth, height: 1, depth: 1)
            let threadsPerGroup = MTLSize(width: Self.fastPathBinHeight, height: 1, depth: 1)
            encoder.dispatchThreadgroups(threadgroups, threadsPerThreadgroup: threadsPerGroup)
            encoder.endEncoding()
        } else {
            encodeClearBins(commandBuffer: commandBuffer)
            guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
                return samplesPerColumn
            }
            encoder.label = "Moving.WaveformAccumulateFallback"
            encoder.setComputePipelineState(shaderLibrary.waveformAccumulateFallbackPipeline)
            encoder.setTexture(gradedTexture, index: 0)
            encoder.setBuffer(binsBuffer, offset: 0, index: 0)
            encoder.setBytes(&uniforms, length: MemoryLayout<WaveformAccumulateUniforms>.stride, index: 1)

            let tgWidth = min(16, max(1, configuration.binWidth))
            let tgHeight = max(
                1,
                min(
                    16,
                    shaderLibrary.waveformAccumulateFallbackPipeline.maxTotalThreadsPerThreadgroup / tgWidth
                )
            )
            encoder.dispatchThreads(
                MTLSize(width: configuration.binWidth, height: sampleCountY, depth: 1),
                threadsPerThreadgroup: MTLSize(width: tgWidth, height: tgHeight, depth: 1)
            )
            encoder.endEncoding()
        }

        return samplesPerColumn
    }

    /// Encodes the waveform trace + IRE graticule display pass into the scope drawable.
    public func encodeDisplay(
        commandBuffer: MTLCommandBuffer,
        drawable: CAMetalDrawable,
        mode: WaveformDisplayMode,
        samplesPerColumn: Float
    ) {
        let renderPass = MTLRenderPassDescriptor()
        renderPass.colorAttachments[0].texture = drawable.texture
        renderPass.colorAttachments[0].loadAction = .dontCare
        renderPass.colorAttachments[0].storeAction = .store

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPass) else {
            return
        }
        encoder.label = "Moving.WaveformDisplay"
        encoder.setRenderPipelineState(shaderLibrary.waveformDisplayPipeline)

        var uniforms = WaveformDisplayUniforms(
            binWidth: UInt32(configuration.binWidth),
            binHeight: UInt32(configuration.binHeight),
            mode: mode.rawValue,
            samplesPerColumn: max(1.0, samplesPerColumn),
            traceGain: configuration.traceGain,
            viewportWidth: Float(drawable.texture.width),
            viewportHeight: Float(drawable.texture.height)
        )
        encoder.setFragmentBuffer(binsBuffer, offset: 0, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<WaveformDisplayUniforms>.stride, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }
}
