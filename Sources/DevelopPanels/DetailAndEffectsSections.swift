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
    var availableLensProfiles: [LensProfile] = []
    var activeLensProfileSummary: String = "Auto"
    var supportsBuiltInRAWProfile: Bool = false
    var onImportLensProfile: (() -> Void)? = nil
    let onEditingChanged: (Bool) -> Void

    private var isModified: Bool {
        let d = EditSettings.default
        return settings.lensCorrection != d.lensCorrection ||
            settings.lensProfileID != d.lensProfileID ||
            settings.removeChromaticAberration != d.removeChromaticAberration ||
            settings.lensDistortionAmount != d.lensDistortionAmount ||
            settings.lensVignettingAmount != d.lensVignettingAmount ||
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
                settings.lensProfileID = d.lensProfileID
                settings.removeChromaticAberration = d.removeChromaticAberration
                settings.lensDistortionAmount = d.lensDistortionAmount
                settings.lensVignettingAmount = d.lensVignettingAmount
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

            if settings.lensCorrection {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text("Profile")
                            .font(DevelopTheme.labelFont)
                            .foregroundStyle(DevelopTheme.labelSecondary)

                        Spacer(minLength: 4)

                        Menu {
                            Button {
                                onEditingChanged(true)
                                settings.lensProfileID = nil
                                onEditingChanged(false)
                            } label: {
                                if settings.lensProfileID == nil {
                                    Label("Auto", systemImage: "checkmark")
                                } else {
                                    Text("Auto")
                                }
                            }

                            if supportsBuiltInRAWProfile {
                                Button {
                                    onEditingChanged(true)
                                    settings.lensProfileID = LensProfileManager.builtInRAWProfileID
                                    onEditingChanged(false)
                                } label: {
                                    if settings.lensProfileID == LensProfileManager.builtInRAWProfileID {
                                        Label("Built-in RAW Profile", systemImage: "checkmark")
                                    } else {
                                        Text("Built-in RAW Profile")
                                    }
                                }
                            }

                            Button {
                                onEditingChanged(true)
                                settings.lensProfileID = LensProfileManager.disabledProfileID
                                onEditingChanged(false)
                            } label: {
                                if settings.lensProfileID == LensProfileManager.disabledProfileID {
                                    Label("None", systemImage: "checkmark")
                                } else {
                                    Text("None")
                                }
                            }

                            if !availableLensProfiles.isEmpty {
                                Divider()
                                ForEach(availableLensProfiles) { profile in
                                    Button {
                                        onEditingChanged(true)
                                        settings.lensProfileID = profile.id
                                        onEditingChanged(false)
                                    } label: {
                                        let label = "\(profile.displayName) (\(profile.source.badgeLabel))"
                                        if settings.lensProfileID == profile.id {
                                            Label(label, systemImage: "checkmark")
                                        } else {
                                            Text(label)
                                        }
                                    }
                                }
                            }

                            if let onImportLensProfile {
                                Divider()
                                Button {
                                    onImportLensProfile()
                                } label: {
                                    Label("Import .lcp Profile…", systemImage: "folder.badge.plus")
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(activeLensProfileSummary)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(DevelopTheme.labelPrimary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 8.5))
                                    .foregroundStyle(DevelopTheme.labelMuted)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(DevelopTheme.wellBackground)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(DevelopTheme.border, lineWidth: 0.75)
                            )
                        }
                        .menuStyle(.borderlessButton)
                        .frame(maxWidth: 195, alignment: .trailing)
                    }

                    Toggle(isOn: Binding(
                        get: { settings.removeChromaticAberration },
                        set: { newVal in
                            onEditingChanged(true)
                            settings.removeChromaticAberration = newVal
                            onEditingChanged(false)
                        }
                    )) {
                        Text("Remove Chromatic Aberration")
                            .font(DevelopTheme.labelFont)
                            .foregroundStyle(DevelopTheme.labelPrimary)
                    }
                    .toggleStyle(.checkbox)

                    ParameterSlider(
                        title: "Distortion",
                        value: $settings.lensDistortionAmount,
                        range: 0...200,
                        defaultValue: EditSettings.default.lensDistortionAmount,
                        step: 1,
                        decimals: 0,
                        unitSuffix: "%",
                        onEditingChanged: onEditingChanged
                    )

                    ParameterSlider(
                        title: "Vignetting",
                        value: $settings.lensVignettingAmount,
                        range: 0...200,
                        defaultValue: EditSettings.default.lensVignettingAmount,
                        step: 1,
                        decimals: 0,
                        unitSuffix: "%",
                        onEditingChanged: onEditingChanged
                    )
                }
                .padding(.leading, 8)
            }

            Rectangle()
                .fill(Color.white.opacity(0.06))
                .frame(height: 1)
                .padding(.vertical, 3)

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
