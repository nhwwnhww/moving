import Foundation
import Metal
import os

/// Thread-safe runtime compiler and pipeline state cache for `VideoEngine` Metal shaders.
/// Avoids relying on Xcode `.metallib` build phases so `swift build` and `swift test` work identically.
public final class VideoShaderLibrary: @unchecked Sendable {
    public let device: MTLDevice
    public let gradingPipeline: MTLComputePipelineState
    public let displayPipeline: MTLRenderPipelineState
    public let waveformAccumulatePipeline: MTLComputePipelineState
    public let waveformAccumulateFallbackPipeline: MTLComputePipelineState
    public let waveformDisplayPipeline: MTLRenderPipelineState

    private static let cacheLock = OSAllocatedUnfairLock<[UInt64: VideoShaderLibrary]>(initialState: [:])

    public static func shared(for device: MTLDevice) throws -> VideoShaderLibrary {
        let registryID = device.registryID
        if let cached = cacheLock.withLock({ $0[registryID] }) {
            return cached
        }
        let created = try VideoShaderLibrary(device: device)
        return cacheLock.withLock { cache in
            if let existing = cache[registryID] {
                return existing
            }
            cache[registryID] = created
            return created
        }
    }

    public init(device: MTLDevice, displayPixelFormat: MTLPixelFormat = .rgba16Float) throws {
        self.device = device
        let options = MTLCompileOptions()
        if #available(macOS 15.0, *) {
            options.mathMode = .safe
            options.mathFloatingPointFunctions = .precise
        }

        let gradingLib: MTLLibrary
        do {
            gradingLib = try device.makeLibrary(source: VideoGradingShaderSource.source, options: options)
        } catch {
            throw VideoEngineError.shaderCompilationFailed(error.localizedDescription)
        }

        let waveformLib: MTLLibrary
        do {
            waveformLib = try device.makeLibrary(source: VideoWaveformShaderSource.source, options: options)
        } catch {
            throw VideoEngineError.shaderCompilationFailed(error.localizedDescription)
        }

        guard let gradeFn = gradingLib.makeFunction(name: VideoGradingShaderSource.gradeKernelName),
              let displayVert = gradingLib.makeFunction(name: VideoGradingShaderSource.displayVertexName),
              let displayFrag = gradingLib.makeFunction(name: VideoGradingShaderSource.displayFragmentName),
              let waveAccumFn = waveformLib.makeFunction(name: VideoWaveformShaderSource.accumulateKernelName),
              let waveFallbackFn = waveformLib.makeFunction(name: VideoWaveformShaderSource.accumulateFallbackKernelName),
              let waveVert = waveformLib.makeFunction(name: VideoWaveformShaderSource.displayVertexName),
              let waveFrag = waveformLib.makeFunction(name: VideoWaveformShaderSource.displayFragmentName) else {
            throw VideoEngineError.pipelineCreationFailed("Missing shader entry point function.")
        }

        do {
            self.gradingPipeline = try device.makeComputePipelineState(function: gradeFn)
            self.waveformAccumulatePipeline = try device.makeComputePipelineState(function: waveAccumFn)
            self.waveformAccumulateFallbackPipeline = try device.makeComputePipelineState(function: waveFallbackFn)

            let displayDesc = MTLRenderPipelineDescriptor()
            displayDesc.vertexFunction = displayVert
            displayDesc.fragmentFunction = displayFrag
            displayDesc.colorAttachments[0].pixelFormat = displayPixelFormat
            self.displayPipeline = try device.makeRenderPipelineState(descriptor: displayDesc)

            let waveDesc = MTLRenderPipelineDescriptor()
            waveDesc.vertexFunction = waveVert
            waveDesc.fragmentFunction = waveFrag
            waveDesc.colorAttachments[0].pixelFormat = displayPixelFormat
            self.waveformDisplayPipeline = try device.makeRenderPipelineState(descriptor: waveDesc)
        } catch {
            throw VideoEngineError.pipelineCreationFailed(error.localizedDescription)
        }
    }
}
