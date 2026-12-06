import EditEngine
import SwiftUI

public struct HistogramView: View {
    public let histogram: Histogram?
    @Binding private var showShadowClipping: Bool
    @Binding private var showHighlightClipping: Bool

    public init(
        histogram: Histogram?,
        showShadowClipping: Binding<Bool> = .constant(false),
        showHighlightClipping: Binding<Bool> = .constant(false)
    ) {
        self.histogram = histogram
        self._showShadowClipping = showShadowClipping
        self._showHighlightClipping = showHighlightClipping
    }

    public var body: some View {
        ZStack(alignment: .top) {
            Canvas { context, size in
                drawGrid(in: &context, size: size)

                guard let histogram else { return }

                drawChannel(histogram.luminance, color: Color.white.opacity(0.22), stroke: Color.white.opacity(0.45), in: &context, size: size)

                context.blendMode = .plusLighter
                drawChannel(histogram.red, color: Color(red: 0.85, green: 0.18, blue: 0.18).opacity(0.45), stroke: Color(red: 1.0, green: 0.3, blue: 0.3).opacity(0.85), in: &context, size: size)
                drawChannel(histogram.green, color: Color(red: 0.18, green: 0.80, blue: 0.25).opacity(0.45), stroke: Color(red: 0.3, green: 0.95, blue: 0.38).opacity(0.85), in: &context, size: size)
                drawChannel(histogram.blue, color: Color(red: 0.20, green: 0.45, blue: 0.95).opacity(0.45), stroke: Color(red: 0.35, green: 0.62, blue: 1.0).opacity(0.85), in: &context, size: size)
            }

            if histogram == nil {
                VStack {
                    Spacer()
                    Text("No Histogram")
                        .font(.system(size: 10.5))
                        .foregroundStyle(DevelopTheme.labelMuted)
                    Spacer()
                }
            }

            HStack {
                Button {
                    showShadowClipping.toggle()
                } label: {
                    ClippingIndicator(
                        isClipped: histogram?.shadowsClipped ?? false,
                        isOverlayEnabled: showShadowClipping,
                        activeColor: Color(red: 0.45, green: 0.72, blue: 1.0),
                        alignLeft: true
                    )
                }
                .buttonStyle(.plain)
                .help("Toggle Shadow Clipping Warning (J)\(histogram?.shadowsClipped == true ? " – Clipped shadows detected" : "")")

                Spacer()

                Button {
                    showHighlightClipping.toggle()
                } label: {
                    ClippingIndicator(
                        isClipped: histogram?.highlightsClipped ?? false,
                        isOverlayEnabled: showHighlightClipping,
                        activeColor: Color(red: 1.0, green: 0.42, blue: 0.35),
                        alignLeft: false
                    )
                }
                .buttonStyle(.plain)
                .help("Toggle Highlight Clipping Warning (J)\(histogram?.highlightsClipped == true ? " – Clipped highlights detected" : "")")
            }
            .padding(5)
        }
        .frame(height: 108)
        .background(DevelopTheme.wellBackground)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .stroke(DevelopTheme.border, lineWidth: 1)
        )
    }

    private func drawGrid(in context: inout GraphicsContext, size: CGSize) {
        let fractions: [CGFloat] = [0.25, 0.5, 0.75]
        for f in fractions {
            let x = size.width * f
            var path = Path()
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x, y: size.height))
            context.stroke(path, with: .color(.white.opacity(0.06)), lineWidth: 1)
        }
        for f in [0.33, 0.67] {
            let y = size.height * f
            var path = Path()
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: size.width, y: y))
            context.stroke(path, with: .color(.white.opacity(0.04)), lineWidth: 1)
        }
    }

    private func drawChannel(_ bins: [Float], color: Color, stroke: Color, in context: inout GraphicsContext, size: CGSize) {
        guard bins.count >= 2 else { return }
        let count = bins.count
        let topPad: CGFloat = 8
        let usableHeight = max(size.height - topPad, 1)

        var fillPath = Path()
        var strokePath = Path()

        fillPath.move(to: CGPoint(x: 0, y: size.height))
        for i in 0..<count {
            let x = (CGFloat(i) / CGFloat(count - 1)) * size.width
            let v = CGFloat(min(max(bins[i], 0), 1))
            let y = size.height - v * usableHeight
            let pt = CGPoint(x: x, y: y)
            fillPath.addLine(to: pt)
            if i == 0 {
                strokePath.move(to: pt)
            } else {
                strokePath.addLine(to: pt)
            }
        }
        fillPath.addLine(to: CGPoint(x: size.width, y: size.height))
        fillPath.closeSubpath()

        context.fill(fillPath, with: .color(color))
        context.stroke(strokePath, with: .color(stroke), lineWidth: 1)
    }
}

private struct ClippingIndicator: View {
    let isClipped: Bool
    let isOverlayEnabled: Bool
    let activeColor: Color
    let alignLeft: Bool

    var body: some View {
        TriangleMarker(pointRight: !alignLeft)
            .fill(isClipped || isOverlayEnabled ? activeColor : Color.white.opacity(0.18))
            .frame(width: 9, height: 9)
            .padding(4)
            .background(
                RoundedRectangle(cornerRadius: 3)
                    .fill(isOverlayEnabled ? Color.white.opacity(0.14) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 3)
                    .stroke(isOverlayEnabled ? activeColor.opacity(0.95) : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
    }
}

private struct TriangleMarker: Shape {
    let pointRight: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        if pointRight {
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        } else {
            path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        }
        path.closeSubpath()
        return path
    }
}

#Preview("Histogram") {
    let bins = (0..<256).map { i -> Float in
        let x = Float(i) / 255.0
        return exp(-pow((x - 0.52) / 0.22, 2))
    }
    let _ = EditSettings.default
    return HistogramView(
        histogram: Histogram(
            red: bins,
            green: bins.map { $0 * 0.9 },
            blue: bins.map { $0 * 0.75 },
            luminance: bins.map { $0 * 0.85 },
            shadowsClipped: false,
            highlightsClipped: true
        )
    )
    .padding()
    .frame(width: 270)
    .background(DevelopTheme.panelBackground)
}

