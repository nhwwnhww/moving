import SwiftUI

public enum DevelopTheme {
    public static let panelBackground = Color(red: 0.149, green: 0.149, blue: 0.149) // #262626
    public static let sectionHeaderBackground = Color(red: 0.184, green: 0.184, blue: 0.184) // #2F2F2F
    public static let wellBackground = Color(red: 0.102, green: 0.102, blue: 0.102) // #1A1A1A
    public static let fieldBackground = Color(red: 0.118, green: 0.118, blue: 0.118) // #1E1E1E
    public static let border = Color.white.opacity(0.08)
    public static let divider = Color.black.opacity(0.45)

    public static let labelPrimary = Color(white: 0.85)
    public static let labelSecondary = Color(white: 0.65)
    public static let labelMuted = Color(white: 0.45)
    public static let accent = Color(red: 0.35, green: 0.62, blue: 0.95)

    public static let sliderTrackDefault = Color(white: 0.30)
    public static let sliderTrackFill = Color(white: 0.56)
    public static let sliderThumb = Color(white: 0.90)

    public static let sectionHeaderFont = Font.system(size: 11.5, weight: .semibold)
    public static let subheaderFont = Font.system(size: 10.5, weight: .semibold)
    public static let labelFont = Font.system(size: 11, weight: .regular)
    public static let valueFont = Font.system(size: 11, weight: .regular).monospacedDigit()
    public static let smallActionFont = Font.system(size: 10.5, weight: .medium)
}

public struct PanelSection<Content: View>: View {
    let title: String
    @Binding var isExpanded: Bool
    var isModified: Bool = false
    let onReset: (() -> Void)?
    @ViewBuilder let content: () -> Content

    public init(
        title: String,
        isExpanded: Binding<Bool>,
        isModified: Bool = false,
        onReset: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self._isExpanded = isExpanded
        self.isModified = isModified
        self.onReset = onReset
        self.content = content
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        isExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(DevelopTheme.labelSecondary)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .frame(width: 10, height: 10)
                        Text(title)
                            .font(DevelopTheme.sectionHeaderFont)
                            .foregroundStyle(DevelopTheme.labelPrimary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()

                if let onReset {
                    Button("Reset") {
                        onReset()
                    }
                    .buttonStyle(.plain)
                    .font(DevelopTheme.smallActionFont)
                    .foregroundStyle(isModified ? DevelopTheme.accent : DevelopTheme.labelMuted)
                    .help("Reset \(title)")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(DevelopTheme.sectionHeaderBackground)

            if isExpanded {
                VStack(alignment: .leading, spacing: 7) {
                    content()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(DevelopTheme.panelBackground)
            }

            Rectangle()
                .fill(DevelopTheme.divider)
                .frame(height: 1)
        }
    }
}
