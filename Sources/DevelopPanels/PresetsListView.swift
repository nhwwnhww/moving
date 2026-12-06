import EditEngine
import SwiftUI

public struct PresetsListView: View {
    private let onApply: (Preset) -> Void
    @State private var hoveredPresetID: String? = nil

    public init(onApply: @escaping (Preset) -> Void) {
        self.onApply = onApply
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(PresetLibrary.builtIn) { preset in
                Button {
                    onApply(preset)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "wand.and.stars")
                            .font(.system(size: 10))
                            .foregroundStyle(DevelopTheme.labelSecondary)
                        Text(preset.name)
                            .font(DevelopTheme.labelFont)
                            .foregroundStyle(DevelopTheme.labelPrimary)
                        Spacer()
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        hoveredPresetID == preset.id
                            ? Color.white.opacity(0.10)
                            : Color.clear
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    hoveredPresetID = hovering ? preset.id : (hoveredPresetID == preset.id ? nil : hoveredPresetID)
                }
            }
        }
        .padding(4)
        .background(DevelopTheme.panelBackground)
        .preferredColorScheme(.dark)
    }
}

#Preview("Presets List") {
    let sample = EditSettings.default
    return PresetsListView { preset in
        _ = PresetLibrary.apply(preset, to: sample)
    }
    .frame(width: 240)
}
