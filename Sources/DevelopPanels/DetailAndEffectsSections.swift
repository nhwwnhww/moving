import EditEngine
import SwiftUI

struct DetailSection: View {
    @Binding var settings: EditSettings
    @Binding var isExpanded: Bool
    let onEditingChanged: (Bool) -> Void

    private var isModified: Bool {
        let d = EditSettings.default
        return settings.sharpening != d.sharpening ||
            settings.luminanceNoiseReduction != d.luminanceNoiseReduction ||
            settings.colorNoiseReduction != d.colorNoiseReduction
    }

    var body: some View {
        PanelSection(
            title: "Detail",
            isExpanded: $isExpanded,
            isModified: isModified,
            onReset: {
                onEditingChanged(true)
                let d = EditSettings.default
                settings.sharpening = d.sharpening
                settings.luminanceNoiseReduction = d.luminanceNoiseReduction
                settings.colorNoiseReduction = d.colorNoiseReduction
                onEditingChanged(false)
            }
        ) {
            ParameterSlider(
                title: "Sharpening",
                value: $settings.sharpening,
                range: 0...150,
                defaultValue: EditSettings.default.sharpening,
                step: 1,
                decimals: 0,
                onEditingChanged: onEditingChanged
            )
            ParameterSlider(
                title: "Luminance NR",
                value: $settings.luminanceNoiseReduction,
                range: 0...100,
                defaultValue: EditSettings.default.luminanceNoiseReduction,
                step: 1,
                decimals: 0,
                onEditingChanged: onEditingChanged
            )
            ParameterSlider(
                title: "Color NR",
                value: $settings.colorNoiseReduction,
                range: 0...100,
                defaultValue: EditSettings.default.colorNoiseReduction,
                step: 1,
                decimals: 0,
                onEditingChanged: onEditingChanged
            )
        }
    }
}

struct OpticsAndEffectsSection: View {
    @Binding var settings: EditSettings
    @Binding var isExpanded: Bool
    let onEditingChanged: (Bool) -> Void

    private var isModified: Bool {
        let d = EditSettings.default
        return settings.lensCorrection != d.lensCorrection ||
            settings.vignetteAmount != d.vignetteAmount ||
            settings.grainAmount != d.grainAmount
    }

    var body: some View {
        PanelSection(
            title: "Optics & Effects",
            isExpanded: $isExpanded,
            isModified: isModified,
            onReset: {
                onEditingChanged(true)
                let d = EditSettings.default
                settings.lensCorrection = d.lensCorrection
                settings.vignetteAmount = d.vignetteAmount
                settings.grainAmount = d.grainAmount
                onEditingChanged(false)
            }
        ) {
            HStack {
                Toggle(isOn: Binding(
                    get: { settings.lensCorrection },
                    set: { newVal in
                        onEditingChanged(true)
                        settings.lensCorrection = newVal
                        onEditingChanged(false)
                    }
                )) {
                    Text("Lens Correction")
                        .font(DevelopTheme.labelFont)
                        .foregroundStyle(DevelopTheme.labelPrimary)
                }
                .toggleStyle(.checkbox)
                Spacer()
            }

            ParameterSlider(
                title: "Vignette",
                value: $settings.vignetteAmount,
                range: -100...100,
                defaultValue: EditSettings.default.vignetteAmount,
                step: 1,
                decimals: 0,
                showPlusSign: true,
                onEditingChanged: onEditingChanged
            )

            ParameterSlider(
                title: "Grain",
                value: $settings.grainAmount,
                range: 0...100,
                defaultValue: EditSettings.default.grainAmount,
                step: 1,
                decimals: 0,
                onEditingChanged: onEditingChanged
            )
        }
    }
}
