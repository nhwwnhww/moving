import AppKit
import DevelopPanels
import EditEngine
import MetalKit
import SwiftUI
import VideoEngine

/// Top-right GPU-driven live Waveform scope (Luma / RGB Overlay / RGB Parade) with zero CPU readback.
/// Hosts a `framebufferOnly: true` `MTKView` whose `CAMetalLayer` is driven directly by
/// `VideoMetalRenderer`'s single command buffer, overlaid with crisp 0–100 IRE scale labels.
struct VideoWaveformView: View {
    private enum Layout {
        static let headerHorizontalPadding: CGFloat = 10
        static let headerVerticalPadding: CGFloat = 6
        static let modePickerWidth: CGFloat = 148
        static let scopeHeight: CGFloat = 144
        static let ireColumnWidth: CGFloat = 24
        static let ireTopBottomPadding: CGFloat = 4
        static let ireFontSize: CGFloat = 8.5
        static let chevronSize: CGFloat = 9
        static let chevronBoxSize: CGFloat = 10
        static let ireLevels: [Int] = [100, 75, 50, 25, 0]
    }

    @ObservedObject var workspace: VideoWorkspaceState

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button {
                    workspace.setWaveformVisible(!workspace.isWaveformVisible)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: Layout.chevronSize, weight: .bold))
                            .foregroundStyle(DevelopTheme.labelSecondary)
                            .rotationEffect(.degrees(workspace.isWaveformVisible ? 90 : 0))
                            .frame(width: Layout.chevronBoxSize, height: Layout.chevronBoxSize)
                        Text("Waveform")
                            .font(DevelopTheme.sectionHeaderFont)
                            .foregroundStyle(DevelopTheme.labelPrimary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()

                if workspace.isWaveformVisible {
                    Picker("", selection: Binding(
                        get: { workspace.waveformMode },
                        set: { workspace.setWaveformMode($0) }
                    )) {
                        ForEach(WaveformDisplayMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.mini)
                    .frame(width: Layout.modePickerWidth)
                }
            }
            .padding(.horizontal, Layout.headerHorizontalPadding)
            .padding(.vertical, Layout.headerVerticalPadding)
            .background(DevelopTheme.sectionHeaderBackground)

            if workspace.isWaveformVisible {
                ZStack(alignment: .leading) {
                    WaveformMetalSurfaceView(workspace: workspace)
                        .frame(height: Layout.scopeHeight)
                        .background(DevelopTheme.wellBackground)

                    ireScaleOverlay
                        .frame(width: Layout.ireColumnWidth, height: Layout.scopeHeight)
                        .allowsHitTesting(false)
                }
                .frame(height: Layout.scopeHeight)
            }

            Rectangle()
                .fill(DevelopTheme.divider)
                .frame(height: 1)
        }
        .onAppear {
            workspace.renderer?.updateWaveformMode(
                workspace.waveformMode,
                isVisible: workspace.isWaveformVisible
            )
        }
    }

    private var ireScaleOverlay: some View {
        VStack(alignment: .trailing, spacing: 0) {
            ForEach(Array(Layout.ireLevels.enumerated()), id: \.offset) { index, level in
                Text("\(level)")
                    .font(.system(size: Layout.ireFontSize, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(DevelopTheme.labelMuted)
                if index < Layout.ireLevels.count - 1 {
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.vertical, Layout.ireTopBottomPadding)
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
    }
}

private struct WaveformMetalSurfaceView: NSViewRepresentable {
    @ObservedObject var workspace: VideoWorkspaceState

    final class Coordinator: NSObject, MTKViewDelegate {
        weak var renderer: VideoMetalRenderer?

        func handleDrawableSizeChange(_ size: CGSize, in view: MTKView) {
            guard size.width >= 1, size.height >= 1 else { return }
            if let metalLayer = view.layer as? CAMetalLayer, metalLayer.drawableSize != size {
                metalLayer.drawableSize = size
            }
            renderer?.updateWaveformDrawableSize(size)
            renderer?.renderCurrentFrame()
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            handleDrawableSizeChange(size, in: view)
        }

        func draw(in view: MTKView) {
            // Live waveform frames are pushed directly inside VideoMetalRenderer's grading pass;
            // `draw(in:)` only satisfies MTKViewDelegate when an explicit redraw is needed.
            renderer?.renderCurrentFrame()
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> MTKView {
        workspace.ensureEngineInitialized()
        let view = NonInteractiveMTKView(
            frame: .zero,
            device: workspace.renderer?.device ?? RenderContext.shared.metalDevice
        )
        view.syncsLayerDrawableSizeImmediately = true
        MetalSurfaceHost.configureHighPrecisionSurface(
            view,
            colorSpace: RenderContext.shared.displayColorSpace,
            framebufferOnly: true,
            isPaused: true,
            autoResizeDrawable: false
        )
        context.coordinator.renderer = workspace.renderer
        view.delegate = context.coordinator
        view.onDrawableSizeDidChange = { [weak coordinator = context.coordinator, weak view] size in
            guard let view else { return }
            coordinator?.handleDrawableSizeChange(size, in: view)
        }
        let initialSize = view.syncBackingDrawableSize()
        workspace.renderer?.attachWaveformLayer(
            view.layer as? CAMetalLayer,
            drawableSize: initialSize
        )
        workspace.renderer?.updateWaveformMode(
            workspace.waveformMode,
            isVisible: workspace.isWaveformVisible
        )
        return view
    }

    func updateNSView(_ nsView: MTKView, context: Context) {
        let syncedSize = (nsView as? NonInteractiveMTKView)?.syncBackingDrawableSize() ?? nsView.drawableSize
        if context.coordinator.renderer !== workspace.renderer {
            context.coordinator.renderer = workspace.renderer
            workspace.renderer?.attachWaveformLayer(
                nsView.layer as? CAMetalLayer,
                drawableSize: syncedSize
            )
            workspace.renderer?.updateWaveformMode(
                workspace.waveformMode,
                isVisible: workspace.isWaveformVisible
            )
        } else if syncedSize.width >= 1, syncedSize.height >= 1 {
            workspace.renderer?.updateWaveformDrawableSize(syncedSize)
        }
    }

    static func dismantleNSView(_ nsView: MTKView, coordinator: Coordinator) {
        nsView.isPaused = true
        nsView.delegate = nil
        (nsView as? NonInteractiveMTKView)?.onDrawableSizeDidChange = nil
        coordinator.renderer?.attachWaveformLayer(nil, drawableSize: .zero)
        coordinator.renderer = nil
    }
}
