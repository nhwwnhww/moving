import EditEngine
import SwiftUI

public struct DevelopPanel: View {
    @Binding private var settings: EditSettings
    private let histogram: Histogram?
    private let asShotTemperature: Double?
    private let asShotTint: Double?
    @Binding private var isCropToolActive: Bool
    @Binding private var showShadowClipping: Bool
    @Binding private var showHighlightClipping: Bool
    private let onEditingChanged: (Bool) -> Void

    @State private var expandHistogram = true
    @State private var expandBasic = true
    @State private var expandToneCurve = false
    @State private var expandHSL = false
    @State private var expandDetail = false
    @State private var expandOptics = false
    @State private var expandCrop = false

    public init(
        settings: Binding<EditSettings>,
        histogram: Histogram?,
        asShotTemperature: Double?,
        asShotTint: Double?,
        isCropToolActive: Binding<Bool>,
        showShadowClipping: Binding<Bool> = .constant(false),
        showHighlightClipping: Binding<Bool> = .constant(false),
        onEditingChanged: @escaping (Bool) -> Void
    ) {
        self._settings = settings
        self.histogram = histogram
        self.asShotTemperature = asShotTemperature
        self.asShotTint = asShotTint
        self._isCropToolActive = isCropToolActive
        self._showShadowClipping = showShadowClipping
        self._showHighlightClipping = showHighlightClipping
        self.onEditingChanged = onEditingChanged
    }

    public var body: some View {
        VStack(spacing: 0) {
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    PanelSection(title: "Histogram", isExpanded: $expandHistogram) {
                        HistogramView(
                            histogram: histogram,
                            showShadowClipping: $showShadowClipping,
                            showHighlightClipping: $showHighlightClipping
                        )
                    }

                    BasicSection(
                        settings: $settings,
                        asShotTemperature: asShotTemperature,
                        asShotTint: asShotTint,
                        isExpanded: $expandBasic,
                        onEditingChanged: onEditingChanged
                    )

                    ToneCurveSection(
                        toneCurve: $settings.toneCurve,
                        histogram: histogram,
                        isExpanded: $expandToneCurve,
                        onEditingChanged: onEditingChanged
                    )

                    HSLSection(
                        hsl: $settings.hsl,
                        isExpanded: $expandHSL,
                        onEditingChanged: onEditingChanged
                    )

                    DetailSection(
                        settings: $settings,
                        isExpanded: $expandDetail,
                        onEditingChanged: onEditingChanged
                    )

                    OpticsAndEffectsSection(
                        settings: $settings,
                        isExpanded: $expandOptics,
                        onEditingChanged: onEditingChanged
                    )

                    CropSection(
                        crop: $settings.crop,
                        isCropToolActive: $isCropToolActive,
                        isExpanded: $expandCrop,
                        onEditingChanged: onEditingChanged
                    )
                }
            }

            HStack(spacing: 8) {
                Button("Sync…") {}
                    .buttonStyle(.plain)
                    .font(DevelopTheme.smallActionFont)
                    .foregroundStyle(DevelopTheme.labelMuted)
                    .disabled(true)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(DevelopTheme.wellBackground.opacity(0.6))
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(DevelopTheme.border.opacity(0.6), lineWidth: 0.75)
                    )
                    .help("Sync Settings across selected photos (Coming Soon)")

                Spacer()

                Button("Reset All") {
                    onEditingChanged(true)
                    settings = .default
                    onEditingChanged(false)
                }
                .buttonStyle(.plain)
                .font(DevelopTheme.smallActionFont)
                .foregroundStyle(settings.isDefault ? DevelopTheme.labelMuted : DevelopTheme.labelPrimary)
                .disabled(settings.isDefault)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(DevelopTheme.wellBackground)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(DevelopTheme.border, lineWidth: 0.75)
                )
                .help("Reset All Settings (Cmd+Shift+R)")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(DevelopTheme.sectionHeaderBackground)
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(DevelopTheme.divider)
                    .frame(height: 1)
            }
        }
        .background(DevelopTheme.panelBackground)
        .preferredColorScheme(.dark)
    }
}

#Preview("Develop Panel") {
    struct PreviewHost: View {
        @State var settings = EditSettings.default
        @State var isCropActive = false

        var body: some View {
            DevelopPanel(
                settings: $settings,
                histogram: nil,
                asShotTemperature: 5500,
                asShotTint: 4,
                isCropToolActive: $isCropActive,
                onEditingChanged: { _ in }
            )
            .frame(width: 290, height: 760)
        }
    }
    return PreviewHost()
}
