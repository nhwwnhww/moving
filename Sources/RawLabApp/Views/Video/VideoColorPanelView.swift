import DevelopPanels
import EditEngine
import Foundation
import SwiftUI
import VideoEngine

/// Right-side Video Inspector split by `VideoDevelopTab`:
/// - `.edit`: Color Management (CST) + 3D LUT (.cube) + Clip Info
/// - `.color`: Primary Wheels (Lift/Gamma/Gain) + Basic sliders
struct VideoColorPanelView: View {
    @ObservedObject var workspace: VideoWorkspaceState
    let mode: VideoDevelopTab

    var body: some View {
        if let timelineClip = workspace.activeTimelineClip {
            VideoColorInspectorContent(
                workspace: workspace,
                mode: mode,
                timelineClip: timelineClip,
                sourceClip: workspace.sourceVideo(for: timelineClip)
            )
        } else if let activeClip = workspace.activeVideo {
            VideoColorInspectorContent(
                workspace: workspace,
                mode: mode,
                timelineClip: nil,
                sourceClip: activeClip
            )
        } else {
            VStack(spacing: 8) {
                Spacer()
                Text("No Clip Selected")
                    .font(DevelopTheme.labelFont)
                    .foregroundStyle(DevelopTheme.labelMuted)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(DevelopTheme.panelBackground)
        }
    }
}

private struct VideoColorInspectorContent: View {
    private enum Layout {
        static let intensityScale: Double = 100.0
        static let intensityStep: Double = 1.0
        static let bypassEpsilon: Double = 0.0001
        static let cornerRadius: CGFloat = 5
        static let badgeCornerRadius: CGFloat = 4
        static let bannerPadding: CGFloat = 8
        static let rowSpacing: CGFloat = 8
        static let labelWidth: CGFloat = 88
    }

    @ObservedObject var workspace: VideoWorkspaceState
    let mode: VideoDevelopTab
    let timelineClip: TimelineClip?
    let sourceClip: VideoItem?

    @State private var colorManagementExpanded = true
    @State private var primaryWheelsExpanded = true
    @State private var basicExpanded = true
    @State private var lutExpanded = true
    @State private var cropExpanded = true
    @State private var clipInfoExpanded = true
    @State private var intensityBeforeBypass: Double?

    private var activeGrade: VideoGradeSettings {
        timelineClip?.grade ?? sourceClip?.grade ?? .default
    }

    private var activeCrop: VideoCropSettings {
        timelineClip?.crop ?? .full
    }

    private var activeClipKey: UUID? {
        timelineClip?.id ?? sourceClip?.id
    }

    var body: some View {
        ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
                switch mode {
                case .edit:
                    colorManagementSection
                    lutSection
                    cropSection
                    clipInfoSection
                case .color:
                    colorTargetBanner
                    primaryWheelsSection
                    basicSection
                case .export:
                    EmptyView()
                }
            }
        }
        .background(DevelopTheme.panelBackground)
        .onChange(of: activeClipKey) { _, _ in
            intensityBeforeBypass = nil
        }
    }

    @ViewBuilder
    private var colorTargetBanner: some View {
        let selectedCount = workspace.selectedTimelineClipIDs.count
        HStack(spacing: 6) {
            Image(systemName: selectedCount > 1 ? "square.stack.3d.up.fill" : "film")
                .font(.system(size: 10.5))
                .foregroundStyle(DevelopTheme.accent)
            Text(
                selectedCount > 1
                    ? "Grading \(selectedCount) Selected Clips"
                    : (sourceClip?.filename ?? "Active Clip")
            )
            .font(DevelopTheme.subheaderFont)
            .foregroundStyle(DevelopTheme.labelPrimary)
            .lineLimit(1)
            .truncationMode(.middle)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(DevelopTheme.sectionHeaderBackground)
        .overlay(
            Rectangle()
                .frame(height: 1)
                .foregroundStyle(DevelopTheme.divider),
            alignment: .bottom
        )
    }

    // MARK: - Color Management

    private var isColorManagementModified: Bool {
        let g = activeGrade
        let d = VideoGradeSettings.default
        return g.inputSpace != d.inputSpace ||
            g.outputSpace != d.outputSpace ||
            g.toneMapping != d.toneMapping
    }

    private var colorManagementSection: some View {
        PanelSection(
            title: "Color Management",
            isExpanded: $colorManagementExpanded,
            isModified: isColorManagementModified,
            onReset: { workspace.resetActiveColorManagement() }
        ) {
            if let hint = sourceClip?.metadata?.logProfileHint,
               hint == .canonLog3Probable,
               !activeGrade.inputSpace.isLog {
                clog3SuggestionBanner
            }

            inspectorRow("Input Space") {
                Picker("", selection: Binding(
                    get: { activeGrade.inputSpace },
                    set: { newSpace in
                        workspace.updateActiveTimelineGrade { $0.inputSpace = newSpace }
                    }
                )) {
                    ForEach(VideoInputColorSpace.allCases) { space in
                        Text(space.displayName).tag(space)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }

            inspectorRow("Output Space") {
                Picker("", selection: Binding(
                    get: { activeGrade.outputSpace },
                    set: { newSpace in
                        workspace.updateActiveTimelineGrade { $0.outputSpace = newSpace }
                    }
                )) {
                    ForEach(VideoOutputColorSpace.allCases) { space in
                        Text(space.displayName).tag(space)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }

            let rollOffApplicable = activeGrade.inputSpace.isLog &&
                !(activeGrade.lut != nil && activeGrade.lutPlacement == .cameraInput)

            HStack(spacing: Layout.rowSpacing) {
                Text("Highlight Roll-Off")
                    .font(DevelopTheme.labelFont)
                    .foregroundStyle(rollOffApplicable ? DevelopTheme.labelSecondary : DevelopTheme.labelMuted)
                Spacer()
                Toggle("", isOn: Binding(
                    get: { activeGrade.toneMapping == .softRollOff },
                    set: { enabled in
                        workspace.updateActiveTimelineGrade { $0.toneMapping = enabled ? .softRollOff : .none }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .disabled(!rollOffApplicable)
            }
            .help(
                rollOffApplicable
                    ? "Smooth C2 highlight shoulder above 75% linear for Log inputs"
                    : "Applies when decoding a Log input color space through the CST"
            )
        }
    }

    private var clog3SuggestionBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("C-Log3 Detected")
                    .font(DevelopTheme.subheaderFont)
                    .foregroundStyle(DevelopTheme.labelPrimary)
                Text("10-bit 4:2:2 Canon profile")
                    .font(.system(size: 10))
                    .foregroundStyle(DevelopTheme.labelSecondary)
            }
            Spacer(minLength: 4)
            Button("Apply") {
                workspace.applySuggestedCanonLog3Input()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)
        }
        .padding(Layout.bannerPadding)
        .background(Color.orange.opacity(0.12))
        .overlay(
            RoundedRectangle(cornerRadius: Layout.cornerRadius)
                .stroke(Color.orange.opacity(0.38), lineWidth: 1)
        )
        .cornerRadius(Layout.cornerRadius)
    }

    // MARK: - Primary Wheels (3-Way Lift / Gamma / Gain)

    private var primaryWheelsSection: some View {
        PanelSection(
            title: "Primary Wheels",
            isExpanded: $primaryWheelsExpanded,
            isModified: activeGrade.primary.areWheelsModified,
            onReset: { workspace.resetActiveWheels() }
        ) {
            HStack(spacing: 6) {
                DaVinciColorWheelControl(
                    title: "Lift",
                    value: wheelBinding(\.lift)
                )
                DaVinciColorWheelControl(
                    title: "Gamma",
                    value: wheelBinding(\.gamma)
                )
                DaVinciColorWheelControl(
                    title: "Gain",
                    value: wheelBinding(\.gain)
                )
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func wheelBinding(_ keyPath: WritableKeyPath<PrimaryGradeSettings, ColorWheelValue>) -> Binding<ColorWheelValue> {
        Binding(
            get: { activeGrade.primary[keyPath: keyPath] },
            set: { newValue in
                workspace.updateActiveTimelineGrade { $0.primary[keyPath: keyPath] = newValue }
            }
        )
    }

    // MARK: - Basic Primary Grading

    private var basicSection: some View {
        PanelSection(
            title: "Basic",
            isExpanded: $basicExpanded,
            isModified: activeGrade.primary.isBasicModified,
            onReset: { workspace.resetActiveBasic() }
        ) {
            ParameterSlider(
                title: "Exposure",
                value: basicBinding(\.exposure),
                range: PrimaryGradeSettings.exposureRange,
                defaultValue: 0,
                step: 0.05,
                decimals: 2,
                unitSuffix: " EV",
                onReset: { resetBasicField(\.exposure) },
                onEditingChanged: { _ in }
            )
            ParameterSlider(
                title: "Contrast",
                value: basicBinding(\.contrast),
                range: PrimaryGradeSettings.percentRange,
                defaultValue: 0,
                step: 1,
                decimals: 0,
                onReset: { resetBasicField(\.contrast) },
                onEditingChanged: { _ in }
            )
            ParameterSlider(
                title: "Highlights",
                value: basicBinding(\.highlights),
                range: PrimaryGradeSettings.percentRange,
                defaultValue: 0,
                step: 1,
                decimals: 0,
                onReset: { resetBasicField(\.highlights) },
                onEditingChanged: { _ in }
            )
            ParameterSlider(
                title: "Shadows",
                value: basicBinding(\.shadows),
                range: PrimaryGradeSettings.percentRange,
                defaultValue: 0,
                step: 1,
                decimals: 0,
                onReset: { resetBasicField(\.shadows) },
                onEditingChanged: { _ in }
            )
            ParameterSlider(
                title: "Temp",
                value: basicBinding(\.temperature),
                range: PrimaryGradeSettings.percentRange,
                defaultValue: 0,
                step: 1,
                decimals: 0,
                onReset: { resetBasicField(\.temperature) },
                onEditingChanged: { _ in }
            )
            ParameterSlider(
                title: "Tint",
                value: basicBinding(\.tint),
                range: PrimaryGradeSettings.percentRange,
                defaultValue: 0,
                step: 1,
                decimals: 0,
                onReset: { resetBasicField(\.tint) },
                onEditingChanged: { _ in }
            )
            ParameterSlider(
                title: "Saturation",
                value: basicBinding(\.saturation),
                range: PrimaryGradeSettings.percentRange,
                defaultValue: 0,
                step: 1,
                decimals: 0,
                onReset: { resetBasicField(\.saturation) },
                onEditingChanged: { _ in }
            )
        }
    }

    private func basicBinding(_ keyPath: WritableKeyPath<PrimaryGradeSettings, Double>) -> Binding<Double> {
        Binding(
            get: { activeGrade.primary[keyPath: keyPath] },
            set: { newValue in
                workspace.updateActiveTimelineGrade { $0.primary[keyPath: keyPath] = newValue }
            }
        )
    }

    private func resetBasicField(_ keyPath: WritableKeyPath<PrimaryGradeSettings, Double>) {
        workspace.updateActiveTimelineGrade { $0.primary[keyPath: keyPath] = 0 }
    }

    // MARK: - 3D LUT (.cube)

    private var lutSection: some View {
        PanelSection(
            title: "3D LUT (.cube)",
            isExpanded: $lutExpanded,
            isModified: activeGrade.lut != nil,
            onReset: {
                intensityBeforeBypass = nil
                workspace.clearActiveLUT()
            }
        ) {
            HStack(spacing: 6) {
                Button {
                    workspace.chooseLUTViaPanel()
                } label: {
                    Label(
                        activeGrade.lut == nil ? "Load .cube LUT…" : "Replace .cube…",
                        systemImage: "cube"
                    )
                    .font(DevelopTheme.smallActionFont)
                    .frame(maxWidth: .infinity)
                }
                .controlSize(.small)

                if activeGrade.lut != nil {
                    let isBypassed = activeGrade.lutIntensity <= Layout.bypassEpsilon
                    Button {
                        toggleLUTBypass(currentlyBypassed: isBypassed)
                    } label: {
                        Text(isBypassed ? "Bypassed" : "Bypass")
                            .font(DevelopTheme.smallActionFont)
                            .foregroundStyle(isBypassed ? Color.black : DevelopTheme.labelPrimary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(isBypassed ? Color.orange : DevelopTheme.sectionHeaderBackground)
                            .cornerRadius(Layout.badgeCornerRadius)
                    }
                    .buttonStyle(.plain)
                    .help("Bypass 3D LUT without unloading")
                }
            }

            if let lut = activeGrade.lut {
                HStack(spacing: 6) {
                    Image(systemName: "cube.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(DevelopTheme.accent)
                    Text(lut.displayName)
                        .font(DevelopTheme.labelFont)
                        .foregroundStyle(DevelopTheme.labelPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Button {
                        intensityBeforeBypass = nil
                        workspace.clearActiveLUT()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(DevelopTheme.labelSecondary)
                    }
                    .buttonStyle(.plain)
                    .help("Clear 3D LUT")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(DevelopTheme.fieldBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: Layout.badgeCornerRadius)
                        .stroke(DevelopTheme.border, lineWidth: 1)
                )
                .cornerRadius(Layout.badgeCornerRadius)

                inspectorRow("Placement") {
                    Picker("", selection: Binding(
                        get: { activeGrade.lutPlacement },
                        set: { newPlacement in
                            workspace.updateActiveTimelineGrade { $0.lutPlacement = newPlacement }
                        }
                    )) {
                        ForEach(LUTPlacement.allCases) { placement in
                            Text(placement.displayName).tag(placement)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }

                inspectorRow("Interpolation") {
                    Picker("", selection: Binding(
                        get: { activeGrade.lutInterpolation },
                        set: { newInterp in
                            workspace.updateActiveTimelineGrade { $0.lutInterpolation = newInterp }
                        }
                    )) {
                        ForEach(LUTInterpolation.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }

                ParameterSlider(
                    title: "Intensity",
                    value: Binding(
                        get: { activeGrade.lutIntensity * Layout.intensityScale },
                        set: { newPercent in
                            let normalized = min(
                                max(newPercent / Layout.intensityScale, VideoGradeSettings.lutIntensityRange.lowerBound),
                                VideoGradeSettings.lutIntensityRange.upperBound
                            )
                            if normalized > Layout.bypassEpsilon {
                                intensityBeforeBypass = nil
                            }
                            workspace.updateActiveTimelineGrade { $0.lutIntensity = normalized }
                        }
                    ),
                    range: 0...Layout.intensityScale,
                    defaultValue: VideoGradeSettings.defaultLUTIntensity * Layout.intensityScale,
                    step: Layout.intensityStep,
                    decimals: 0,
                    unitSuffix: "%",
                    onReset: {
                        intensityBeforeBypass = nil
                        workspace.updateActiveTimelineGrade {
                            $0.lutIntensity = VideoGradeSettings.defaultLUTIntensity
                        }
                    },
                    onEditingChanged: { _ in }
                )
            }

            if let lutError = workspace.lutErrorMessage {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.red)
                    Text(lutError)
                        .font(.system(size: 10.5))
                        .foregroundStyle(DevelopTheme.labelPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if activeGrade.lut != nil {
                        Button("Clear") {
                            intensityBeforeBypass = nil
                            workspace.clearActiveLUT()
                        }
                        .font(DevelopTheme.smallActionFont)
                        .buttonStyle(.borderless)
                    }
                }
                .padding(Layout.bannerPadding)
                .background(Color.red.opacity(0.14))
                .overlay(
                    RoundedRectangle(cornerRadius: Layout.cornerRadius)
                        .stroke(Color.red.opacity(0.45), lineWidth: 1)
                )
                .cornerRadius(Layout.cornerRadius)
            }
        }
    }

    private func toggleLUTBypass(currentlyBypassed: Bool) {
        if currentlyBypassed {
            let restored = intensityBeforeBypass ?? VideoGradeSettings.defaultLUTIntensity
            let target = restored > Layout.bypassEpsilon ? restored : VideoGradeSettings.defaultLUTIntensity
            intensityBeforeBypass = nil
            workspace.updateActiveTimelineGrade { $0.lutIntensity = target }
        } else {
            intensityBeforeBypass = activeGrade.lutIntensity
            workspace.updateActiveTimelineGrade { $0.lutIntensity = 0.0 }
        }
    }

    // MARK: - Crop

    private var cropSection: some View {
        PanelSection(
            title: "Crop",
            isExpanded: $cropExpanded,
            isModified: !activeCrop.isDefault,
            onReset: { workspace.resetActiveTimelineCrop() }
        ) {
            HStack(spacing: 6) {
                Button {
                    workspace.toggleCropEditing()
                } label: {
                    Label(
                        workspace.isEditingCrop ? "Done Cropping" : "Edit Crop (C)",
                        systemImage: "crop"
                    )
                    .font(DevelopTheme.smallActionFont)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 3)
                }
                .buttonStyle(.borderedProminent)
                .tint(workspace.isEditingCrop ? Color.orange : DevelopTheme.accent)
                .controlSize(.small)

                Button("Reset") {
                    workspace.resetActiveTimelineCrop()
                }
                .font(DevelopTheme.smallActionFont)
                .controlSize(.small)
                .disabled(activeCrop.isDefault)
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 54), spacing: 5)], spacing: 5) {
                ForEach(VideoCropAspectRatio.allCases) { preset in
                    let isSelected = activeCrop.aspectPreset == preset
                    Button {
                        workspace.applyCropAspectPreset(preset)
                    } label: {
                        Text(preset.displayName)
                            .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? .white : DevelopTheme.labelSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .background(isSelected ? DevelopTheme.accent : DevelopTheme.fieldBackground)
                            .overlay(
                                RoundedRectangle(cornerRadius: Layout.badgeCornerRadius)
                                    .stroke(isSelected ? DevelopTheme.accent : DevelopTheme.border, lineWidth: 1)
                            )
                            .cornerRadius(Layout.badgeCornerRadius)
                    }
                    .buttonStyle(.plain)
                }
            }

            ParameterSlider(
                title: "Left",
                value: cropEdgeBinding(
                    get: { activeCrop.leftInset * 100.0 },
                    set: { pct, commit in
                        let newLeft = min(max(pct / 100.0, 0), max(0, 1.0 - activeCrop.rightInset - VideoCropSettings.minimumExtent))
                        let newWidth = max(VideoCropSettings.minimumExtent, 1.0 - newLeft - activeCrop.rightInset)
                        let updated = VideoCropSettings(
                            minX: newLeft,
                            minY: activeCrop.minY,
                            width: newWidth,
                            height: activeCrop.height,
                            aspectPreset: .free
                        )
                        workspace.updateActiveTimelineCrop(updated, commitUndo: commit)
                    }
                ),
                range: 0...45,
                defaultValue: 0,
                step: 0.5,
                decimals: 1,
                unitSuffix: "%",
                onReset: {
                    let newWidth = max(VideoCropSettings.minimumExtent, activeCrop.minX + activeCrop.width)
                    workspace.updateActiveTimelineCrop(
                        VideoCropSettings(minX: 0, minY: activeCrop.minY, width: newWidth, height: activeCrop.height, aspectPreset: .free),
                        commitUndo: true
                    )
                },
                onEditingChanged: { editing in
                    if !editing {
                        workspace.updateActiveTimelineCrop(activeCrop, commitUndo: true)
                    }
                }
            )

            ParameterSlider(
                title: "Right",
                value: cropEdgeBinding(
                    get: { activeCrop.rightInset * 100.0 },
                    set: { pct, commit in
                        let newRight = min(max(pct / 100.0, 0), max(0, 1.0 - activeCrop.leftInset - VideoCropSettings.minimumExtent))
                        let newWidth = max(VideoCropSettings.minimumExtent, 1.0 - activeCrop.leftInset - newRight)
                        let updated = VideoCropSettings(
                            minX: activeCrop.minX,
                            minY: activeCrop.minY,
                            width: newWidth,
                            height: activeCrop.height,
                            aspectPreset: .free
                        )
                        workspace.updateActiveTimelineCrop(updated, commitUndo: commit)
                    }
                ),
                range: 0...45,
                defaultValue: 0,
                step: 0.5,
                decimals: 1,
                unitSuffix: "%",
                onReset: {
                    let newWidth = max(VideoCropSettings.minimumExtent, 1.0 - activeCrop.minX)
                    workspace.updateActiveTimelineCrop(
                        VideoCropSettings(minX: activeCrop.minX, minY: activeCrop.minY, width: newWidth, height: activeCrop.height, aspectPreset: .free),
                        commitUndo: true
                    )
                },
                onEditingChanged: { editing in
                    if !editing {
                        workspace.updateActiveTimelineCrop(activeCrop, commitUndo: true)
                    }
                }
            )

            ParameterSlider(
                title: "Top",
                value: cropEdgeBinding(
                    get: { activeCrop.topInset * 100.0 },
                    set: { pct, commit in
                        let newTop = min(max(pct / 100.0, 0), max(0, 1.0 - activeCrop.bottomInset - VideoCropSettings.minimumExtent))
                        let newHeight = max(VideoCropSettings.minimumExtent, 1.0 - newTop - activeCrop.bottomInset)
                        let updated = VideoCropSettings(
                            minX: activeCrop.minX,
                            minY: newTop,
                            width: activeCrop.width,
                            height: newHeight,
                            aspectPreset: .free
                        )
                        workspace.updateActiveTimelineCrop(updated, commitUndo: commit)
                    }
                ),
                range: 0...45,
                defaultValue: 0,
                step: 0.5,
                decimals: 1,
                unitSuffix: "%",
                onReset: {
                    let newHeight = max(VideoCropSettings.minimumExtent, activeCrop.minY + activeCrop.height)
                    workspace.updateActiveTimelineCrop(
                        VideoCropSettings(minX: activeCrop.minX, minY: 0, width: activeCrop.width, height: newHeight, aspectPreset: .free),
                        commitUndo: true
                    )
                },
                onEditingChanged: { editing in
                    if !editing {
                        workspace.updateActiveTimelineCrop(activeCrop, commitUndo: true)
                    }
                }
            )

            ParameterSlider(
                title: "Bottom",
                value: cropEdgeBinding(
                    get: { activeCrop.bottomInset * 100.0 },
                    set: { pct, commit in
                        let newBottom = min(max(pct / 100.0, 0), max(0, 1.0 - activeCrop.topInset - VideoCropSettings.minimumExtent))
                        let newHeight = max(VideoCropSettings.minimumExtent, 1.0 - activeCrop.topInset - newBottom)
                        let updated = VideoCropSettings(
                            minX: activeCrop.minX,
                            minY: activeCrop.minY,
                            width: activeCrop.width,
                            height: newHeight,
                            aspectPreset: .free
                        )
                        workspace.updateActiveTimelineCrop(updated, commitUndo: commit)
                    }
                ),
                range: 0...45,
                defaultValue: 0,
                step: 0.5,
                decimals: 1,
                unitSuffix: "%",
                onReset: {
                    let newHeight = max(VideoCropSettings.minimumExtent, 1.0 - activeCrop.minY)
                    workspace.updateActiveTimelineCrop(
                        VideoCropSettings(minX: activeCrop.minX, minY: activeCrop.minY, width: activeCrop.width, height: newHeight, aspectPreset: .free),
                        commitUndo: true
                    )
                },
                onEditingChanged: { editing in
                    if !editing {
                        workspace.updateActiveTimelineCrop(activeCrop, commitUndo: true)
                    }
                }
            )
        }
    }

    private func cropEdgeBinding(
        get: @escaping () -> Double,
        set: @escaping (Double, Bool) -> Void
    ) -> Binding<Double> {
        Binding(
            get: get,
            set: { set($0, false) }
        )
    }

    // MARK: - Clip Info

    private var clipInfoSection: some View {
        PanelSection(
            title: "Clip Info",
            isExpanded: $clipInfoExpanded
        ) {
            infoRow("File", value: sourceClip?.filename ?? "—")

            if let meta = sourceClip?.metadata {
                infoRow("Resolution", value: "\(meta.pixelWidth) × \(meta.pixelHeight)")
                infoRow("Codec", value: VideoMetadataDisplay.codecSummary(meta))
                infoRow("Frame Rate", value: VideoMetadataDisplay.fpsLabel(meta.nominalFrameRate))
                infoRow("Duration", value: VideoMetadataDisplay.shortDuration(meta.durationSeconds))

                if let camera = VideoMetadataDisplay.cameraLabel(meta) {
                    infoRow("Camera", value: camera)
                }
                if let logLabel = meta.logProfileHint.badgeText {
                    infoRow("Log Profile", value: logLabel)
                }
                if let colorTag = VideoMetadataDisplay.colorTagSummary(meta) {
                    infoRow("Color Tags", value: colorTag)
                }
                if let bytes = meta.fileSizeBytes {
                    infoRow("Size", value: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                }
            } else {
                Text("Reading clip metadata…")
                    .font(DevelopTheme.labelFont)
                    .foregroundStyle(DevelopTheme.labelMuted)
            }
        }
    }

    private func inspectorRow<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(spacing: Layout.rowSpacing) {
            Text(title)
                .font(DevelopTheme.labelFont)
                .foregroundStyle(DevelopTheme.labelSecondary)
                .frame(width: Layout.labelWidth, alignment: .leading)
                .lineLimit(1)
            content()
        }
    }

    private func infoRow(_ title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Layout.rowSpacing) {
            Text(title)
                .font(DevelopTheme.labelFont)
                .foregroundStyle(DevelopTheme.labelSecondary)
                .frame(width: Layout.labelWidth, alignment: .leading)
            Spacer(minLength: 4)
            Text(value)
                .font(DevelopTheme.valueFont)
                .foregroundStyle(DevelopTheme.labelPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

private struct DaVinciColorWheelControl: View {
    private enum Layout {
        static let wheelDiameter: CGFloat = 74
        static let puckDiameter: CGFloat = 10
        static let masterTrackHeight: CGFloat = 14
        static let masterThumbWidth: CGFloat = 8
        static let masterThumbHeight: CGFloat = 12
    }

    let title: String
    @Binding var value: ColorWheelValue

    var body: some View {
        VStack(spacing: 5) {
            Text(title)
                .font(DevelopTheme.smallActionFont)
                .foregroundStyle(value.isZero ? DevelopTheme.labelSecondary : DevelopTheme.labelPrimary)

            wheelDisc
            masterSlider

            Text(String(format: "%+.2f", value.master))
                .font(DevelopTheme.valueFont)
                .foregroundStyle(abs(value.master) > 0.001 ? DevelopTheme.labelPrimary : DevelopTheme.labelMuted)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity)
    }

    private var wheelDisc: some View {
        let radius = Layout.wheelDiameter * 0.5
        let puckTravelRadius = radius - Layout.puckDiameter * 0.5 - 2
        let offset = value.wheelOffset
        let puckX = CGFloat(offset.x) * puckTravelRadius
        let puckY = CGFloat(offset.y) * puckTravelRadius

        return ZStack {
            Circle()
                .fill(
                    AngularGradient(
                        gradient: Gradient(colors: [
                            Color(red: 1, green: 0, blue: 0),
                            Color(red: 1, green: 1, blue: 0),
                            Color(red: 0, green: 1, blue: 0),
                            Color(red: 0, green: 1, blue: 1),
                            Color(red: 0, green: 0, blue: 1),
                            Color(red: 1, green: 0, blue: 1),
                            Color(red: 1, green: 0, blue: 0)
                        ]),
                        center: .center
                    )
                )
                .overlay(
                    RadialGradient(
                        gradient: Gradient(colors: [
                            Color.white.opacity(0.92),
                            Color.white.opacity(0.35),
                            Color.clear
                        ]),
                        center: .center,
                        startRadius: 0,
                        endRadius: radius
                    )
                )
                .overlay(Color.black.opacity(0.18))
                .clipShape(Circle())

            Path { path in
                path.move(to: CGPoint(x: radius, y: 4))
                path.addLine(to: CGPoint(x: radius, y: Layout.wheelDiameter - 4))
                path.move(to: CGPoint(x: 4, y: radius))
                path.addLine(to: CGPoint(x: Layout.wheelDiameter - 4, y: radius))
            }
            .stroke(Color.black.opacity(0.28), lineWidth: 0.75)

            Circle()
                .strokeBorder(DevelopTheme.border, lineWidth: 1)

            Circle()
                .fill(Color.white)
                .frame(width: Layout.puckDiameter, height: Layout.puckDiameter)
                .overlay(Circle().stroke(Color.black.opacity(0.85), lineWidth: 1.5))
                .shadow(color: Color.black.opacity(0.5), radius: 1.5)
                .offset(x: puckX, y: puckY)
        }
        .frame(width: Layout.wheelDiameter, height: Layout.wheelDiameter)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    let dx = (drag.location.x - radius) / max(puckTravelRadius, 1)
                    let dy = (drag.location.y - radius) / max(puckTravelRadius, 1)
                    var updated = value
                    updated.setWheelOffset(x: dx, y: dy)
                    value = updated
                }
        )
        .onTapGesture(count: 2) {
            var updated = value
            updated.resetRGB()
            value = updated
        }
        .help("Drag to adjust \(title) tint; double-click to reset RGB")
    }

    private var masterSlider: some View {
        GeometryReader { geo in
            let trackW = max(geo.size.width, 1)
            let normalized = (value.master - ColorWheelValue.valueRange.lowerBound) /
                (ColorWheelValue.valueRange.upperBound - ColorWheelValue.valueRange.lowerBound)
            let clampedNorm = min(max(normalized, 0), 1)
            let thumbX = clampedNorm * (trackW - Layout.masterThumbWidth)

            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(
                        LinearGradient(
                            colors: [Color(white: 0.10), Color(white: 0.42), Color(white: 0.85)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(height: 5)

                Rectangle()
                    .fill(Color.white.opacity(0.5))
                    .frame(width: 1, height: 8)
                    .position(x: trackW * 0.5, y: Layout.masterTrackHeight * 0.5)

                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(white: 0.92))
                    .overlay(
                        RoundedRectangle(cornerRadius: 2)
                            .stroke(Color.black.opacity(0.75), lineWidth: 1)
                    )
                    .frame(width: Layout.masterThumbWidth, height: Layout.masterThumbHeight)
                    .offset(x: thumbX)
            }
            .frame(height: Layout.masterTrackHeight)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let frac = min(max(drag.location.x / trackW, 0), 1)
                        let newMaster = ColorWheelValue.valueRange.lowerBound +
                            frac * (ColorWheelValue.valueRange.upperBound - ColorWheelValue.valueRange.lowerBound)
                        var updated = value
                        updated.master = abs(newMaster) < 0.025 ? 0 : newMaster
                        value = updated
                    }
            )
            .onTapGesture(count: 2) {
                var updated = value
                updated.master = 0
                value = updated
            }
        }
        .frame(width: Layout.wheelDiameter, height: Layout.masterTrackHeight)
        .help("\(title) master luminance; double-click to reset")
    }
}

/// Shared video metadata formatting helpers used across `VideoLibraryView`, `VideoDevelopView`,
/// `VideoColorPanelView`, and `VideoClipsStripView`.
enum VideoMetadataDisplay {
    private static let secondsPerMinute = 60
    private static let secondsPerHour = 3600

    static func codecSummary(_ meta: VideoAssetMetadata) -> String {
        var parts = [meta.codecDisplayName]
        if let bitDepth = meta.bitDepth {
            parts.append("\(bitDepth)-bit")
        }
        if let chroma = meta.chromaSubsampling {
            parts.append(chroma.rawValue)
        }
        return parts.joined(separator: " ")
    }

    static func fpsLabel(_ fps: Double) -> String {
        guard fps.isFinite, fps > 0 else { return "—" }
        let rounded = fps.rounded()
        if abs(fps - rounded) < 0.01 {
            return "\(Int(rounded)) fps"
        }
        return String(format: "%.2f fps", fps)
    }

    static func shortDuration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let totalSeconds = Int(seconds.rounded(.down))
        let hours = totalSeconds / secondsPerHour
        let minutes = (totalSeconds % secondsPerHour) / secondsPerMinute
        let secs = totalSeconds % secondsPerMinute
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    @MainActor
    static func smpteTimecode(seconds: Double, fps: Double) -> String {
        let safeFPS = (fps.isFinite && fps > 0) ? fps : VideoPlayerController.defaultFrameRate
        let nominalFPS = max(1, Int(safeFPS.rounded()))
        let clampedSeconds = (seconds.isFinite && seconds >= 0) ? seconds : 0
        let totalFrames = max(0, Int((clampedSeconds * safeFPS).rounded(.down)))
        let frames = totalFrames % nominalFPS
        let totalWholeSeconds = totalFrames / nominalFPS
        let secs = totalWholeSeconds % secondsPerMinute
        let mins = (totalWholeSeconds / secondsPerMinute) % secondsPerMinute
        let hours = totalWholeSeconds / secondsPerHour
        return String(format: "%02d:%02d:%02d:%02d", hours, mins, secs, frames)
    }

    static func cameraLabel(_ meta: VideoAssetMetadata) -> String? {
        let components = [meta.cameraMake, meta.cameraModel]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return components.isEmpty ? nil : components.joined(separator: " ")
    }

    static func colorTagSummary(_ meta: VideoAssetMetadata) -> String? {
        let components = [meta.colorPrimaries, meta.transferFunction, meta.ycbcrMatrix]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
        return components.isEmpty ? nil : components.joined(separator: " / ")
    }
}
