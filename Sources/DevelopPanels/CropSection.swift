import EditEngine
import SwiftUI

struct CropSection: View {
    @Binding var crop: CropSettings
    @Binding var isCropToolActive: Bool
    @Binding var isExpanded: Bool
    let onEditingChanged: (Bool) -> Void

    private var isModified: Bool {
        crop != .none
    }

    var body: some View {
        PanelSection(
            title: "Crop & Rotate",
            isExpanded: $isExpanded,
            isModified: isModified,
            onReset: {
                onEditingChanged(true)
                crop = .none
                onEditingChanged(false)
            }
        ) {
            HStack(spacing: 8) {
                Button {
                    isCropToolActive.toggle()
                } label: {
                    Label("Crop Overlay", systemImage: "crop")
                        .font(DevelopTheme.smallActionFont)
                        .foregroundStyle(isCropToolActive ? Color.white : DevelopTheme.labelPrimary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity)
                        .background(isCropToolActive ? DevelopTheme.accent : DevelopTheme.wellBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(isCropToolActive ? DevelopTheme.accent : DevelopTheme.border, lineWidth: 0.75)
                        )
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 6) {
                Text("Aspect")
                    .font(DevelopTheme.labelFont)
                    .foregroundStyle(DevelopTheme.labelSecondary)

                Spacer()

                Picker("", selection: Binding(
                    get: { crop.aspectRatio },
                    set: { newValue in
                        onEditingChanged(true)
                        crop.aspectRatio = newValue
                        onEditingChanged(false)
                    }
                )) {
                    ForEach(AspectRatio.allCases, id: \.self) { ratio in
                        Text(ratio.displayName).tag(ratio)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .frame(width: 118)
            }

            ParameterSlider(
                title: "Straighten",
                value: $crop.angle,
                range: -45...45,
                defaultValue: 0,
                step: 0.1,
                decimals: 1,
                unitSuffix: "°",
                showPlusSign: true,
                onEditingChanged: onEditingChanged
            )

            HStack(spacing: 6) {
                Text("Transform")
                    .font(DevelopTheme.labelFont)
                    .foregroundStyle(DevelopTheme.labelSecondary)

                Spacer()

                TransformIconButton(systemName: "rotate.left", help: "Rotate 90° Counter-Clockwise") {
                    onEditingChanged(true)
                    crop.quarterTurns = (crop.quarterTurns + 3) % 4
                    onEditingChanged(false)
                }

                TransformIconButton(systemName: "rotate.right", help: "Rotate 90° Clockwise") {
                    onEditingChanged(true)
                    crop.quarterTurns = (crop.quarterTurns + 1) % 4
                    onEditingChanged(false)
                }

                TransformIconButton(
                    systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right",
                    isActive: crop.flipHorizontal,
                    help: "Flip Horizontal"
                ) {
                    onEditingChanged(true)
                    crop.flipHorizontal.toggle()
                    onEditingChanged(false)
                }
            }
        }
    }
}

private struct TransformIconButton: View {
    let systemName: String
    var isActive: Bool = false
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isActive ? Color.white : DevelopTheme.labelPrimary)
                .frame(width: 28, height: 22)
                .background(isActive ? DevelopTheme.accent : DevelopTheme.wellBackground)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(isActive ? DevelopTheme.accent : DevelopTheme.border, lineWidth: 0.75)
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

private extension AspectRatio {
    var displayName: String {
        switch self {
        case .original: return "Original"
        case .free: return "Free"
        case .square: return "1:1 Square"
        case .r4x5: return "4:5"
        case .r3x2: return "3:2"
        case .r16x9: return "16:9"
        }
    }
}
