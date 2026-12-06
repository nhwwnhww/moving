import EditEngine
import SwiftUI

struct ToneCurveSection: View {
    @Binding var toneCurve: ToneCurve
    let histogram: Histogram?
    @Binding var isExpanded: Bool
    let onEditingChanged: (Bool) -> Void

    var body: some View {
        PanelSection(
            title: "Tone Curve",
            isExpanded: $isExpanded,
            isModified: toneCurve != .linear,
            onReset: {
                onEditingChanged(true)
                toneCurve = .linear
                onEditingChanged(false)
            }
        ) {
            ToneCurveEditorView(
                toneCurve: $toneCurve,
                histogram: histogram,
                onEditingChanged: onEditingChanged
            )
        }
    }
}

struct ToneCurveEditorView: View {
    @Binding var toneCurve: ToneCurve
    let histogram: Histogram?
    let onEditingChanged: (Bool) -> Void

    @State private var activeIndex: Int? = nil
    @State private var isDragging = false
    @State private var lastTapIndex: Int? = nil
    @State private var lastTapDate: Date = .distantPast

    private let hitRadius: CGFloat = 11
    private let minPointSpacing: Double = 0.015

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            GeometryReader { geo in
                let size = geo.size
                ZStack {
                    Canvas { context, canvasSize in
                        drawBackgroundHistogram(in: &context, size: canvasSize)
                        drawGrid(in: &context, size: canvasSize)
                        drawMonotoneCurve(in: &context, size: canvasSize)
                        drawControlPoints(in: &context, size: canvasSize)
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { gesture in
                            handleDragChanged(gesture, size: size)
                        }
                        .onEnded { gesture in
                            handleDragEnded(gesture, size: size)
                        }
                )
            }
            .aspectRatio(1, contentMode: .fit)
            .background(DevelopTheme.wellBackground)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(DevelopTheme.border, lineWidth: 1)
            )

            HStack {
                if let idx = activeIndex, toneCurve.points.indices.contains(idx) {
                    let pt = toneCurve.points[idx]
                    Text("In \(Int((pt.x * 255).rounded()))  Out \(Int((pt.y * 255).rounded()))")
                        .font(DevelopTheme.valueFont)
                        .foregroundStyle(DevelopTheme.labelSecondary)
                } else {
                    Text("Click to add • Drag to move • Double-click point to delete")
                        .font(.system(size: 9.5))
                        .foregroundStyle(DevelopTheme.labelMuted)
                        .lineLimit(1)
                }
                Spacer()
            }
        }
    }

    // MARK: - Interaction

    private func normalizedPoint(from location: CGPoint, size: CGSize) -> CurvePoint {
        let x = min(max(Double(location.x / max(size.width, 1)), 0), 1)
        let y = min(max(1.0 - Double(location.y / max(size.height, 1)), 0), 1)
        return CurvePoint(x: x, y: y)
    }

    private func viewPoint(for point: CurvePoint, size: CGSize) -> CGPoint {
        CGPoint(
            x: CGFloat(point.x) * size.width,
            y: CGFloat(1.0 - point.y) * size.height
        )
    }

    private func nearestPointIndex(to location: CGPoint, size: CGSize) -> Int? {
        var bestIndex: Int?
        var bestDist = hitRadius
        for (i, pt) in toneCurve.points.enumerated() {
            let vp = viewPoint(for: pt, size: size)
            let d = hypot(vp.x - location.x, vp.y - location.y)
            if d <= bestDist {
                bestDist = d
                bestIndex = i
            }
        }
        return bestIndex
    }

    private func handleDragChanged(_ gesture: DragGesture.Value, size: CGSize) {
        if !isDragging {
            // Do not start a drag if it's a pure stationary click that might become a double-click on an existing point;
            // however we do want single-click-and-drag on empty space to add & drag, and drag on existing point to move.
            if let hitIdx = nearestPointIndex(to: gesture.startLocation, size: size) {
                // Only begin mutating once pointer actually moves > 1pt, or on release if needed.
                let moved = hypot(gesture.translation.width, gesture.translation.height)
                if moved < 1.5 {
                    activeIndex = hitIdx
                    return
                }
                isDragging = true
                activeIndex = hitIdx
                onEditingChanged(true)
            } else {
                // Empty space: add point immediately and drag it
                let moved = hypot(gesture.translation.width, gesture.translation.height)
                if moved < 1.5 {
                    return
                }
                isDragging = true
                onEditingChanged(true)
                let newPt = normalizedPoint(from: gesture.startLocation, size: size)
                activeIndex = insertClampedPoint(newPt)
            }
        }

        guard isDragging, let idx = activeIndex, toneCurve.points.indices.contains(idx) else { return }
        let target = normalizedPoint(from: gesture.location, size: size)
        updatePoint(at: idx, to: target)
    }

    private func handleDragEnded(_ gesture: DragGesture.Value, size: CGSize) {
        let moved = hypot(gesture.translation.width, gesture.translation.height)
        if isDragging {
            if let idx = activeIndex, toneCurve.points.indices.contains(idx) {
                let target = normalizedPoint(from: gesture.location, size: size)
                updatePoint(at: idx, to: target)
            }
            isDragging = false
            onEditingChanged(false)
        } else if moved < 2.5 {
            if let hitIdx = nearestPointIndex(to: gesture.location, size: size) {
                let now = Date()
                if lastTapIndex == hitIdx && now.timeIntervalSince(lastTapDate) < 0.35 {
                    lastTapIndex = nil
                    lastTapDate = .distantPast
                    deletePoint(at: hitIdx)
                } else {
                    activeIndex = hitIdx
                    lastTapIndex = hitIdx
                    lastTapDate = now
                }
            } else {
                // Stationary single click on empty space adds a point
                let newPt = normalizedPoint(from: gesture.location, size: size)
                onEditingChanged(true)
                activeIndex = insertClampedPoint(newPt)
                onEditingChanged(false)
                lastTapIndex = nil
                lastTapDate = .distantPast
            }
        }
    }

    private func deletePoint(at hitIdx: Int) {
        guard toneCurve.points.count > 2 else { return }
        var pts = toneCurve.points
        guard pts.indices.contains(hitIdx) else { return }
        onEditingChanged(true)
        pts.remove(at: hitIdx)
        toneCurve.points = pts
        activeIndex = nil
        onEditingChanged(false)
    }

    private func insertClampedPoint(_ point: CurvePoint) -> Int {
        var pts = toneCurve.points
        if pts.isEmpty {
            pts = [CurvePoint(x: 0, y: 0), CurvePoint(x: 1, y: 1)]
        }
        let clampedX = min(max(point.x, 0), 1)
        let clampedY = min(max(point.y, 0), 1)

        // Avoid colliding with an existing x
        let insertIdx = pts.firstIndex(where: { $0.x > clampedX }) ?? pts.count
        var finalX = clampedX
        if insertIdx > 0 {
            finalX = max(finalX, pts[insertIdx - 1].x + minPointSpacing)
        }
        if insertIdx < pts.count {
            finalX = min(finalX, pts[insertIdx].x - minPointSpacing)
        }
        if insertIdx > 0 && insertIdx < pts.count && pts[insertIdx].x - pts[insertIdx - 1].x < minPointSpacing * 2 {
            finalX = (pts[insertIdx - 1].x + pts[insertIdx].x) * 0.5
        }
        let inserted = CurvePoint(x: min(max(finalX, 0), 1), y: clampedY)
        pts.insert(inserted, at: insertIdx)
        pts.sort { $0.x < $1.x }
        toneCurve.points = pts
        return pts.firstIndex(of: inserted) ?? min(insertIdx, pts.count - 1)
    }

    private func updatePoint(at index: Int, to target: CurvePoint) {
        var pts = toneCurve.points
        guard pts.indices.contains(index) else { return }
        let minX: Double = index == 0 ? 0.0 : pts[index - 1].x + minPointSpacing
        let maxX: Double = index == pts.count - 1 ? 1.0 : pts[index + 1].x - minPointSpacing
        let clampedX = min(max(target.x, minX), max(minX, maxX))
        let clampedY = min(max(target.y, 0.0), 1.0)
        pts[index] = CurvePoint(x: clampedX, y: clampedY)
        toneCurve.points = pts
    }

    // MARK: - Drawing

    private func drawBackgroundHistogram(in context: inout GraphicsContext, size: CGSize) {
        guard let bins = histogram?.luminance, bins.count >= 2 else { return }
        var path = Path()
        path.move(to: CGPoint(x: 0, y: size.height))
        for i in 0..<bins.count {
            let x = (CGFloat(i) / CGFloat(bins.count - 1)) * size.width
            let v = CGFloat(min(max(bins[i], 0), 1))
            let y = size.height - v * (size.height * 0.9)
            path.addLine(to: CGPoint(x: x, y: y))
        }
        path.addLine(to: CGPoint(x: size.width, y: size.height))
        path.closeSubpath()
        context.fill(path, with: .color(.white.opacity(0.10)))
    }

    private func drawGrid(in context: inout GraphicsContext, size: CGSize) {
        for i in 1...3 {
            let f = CGFloat(i) / 4.0
            var h = Path()
            h.move(to: CGPoint(x: 0, y: size.height * f))
            h.addLine(to: CGPoint(x: size.width, y: size.height * f))
            context.stroke(h, with: .color(.white.opacity(0.08)), lineWidth: 1)

            var v = Path()
            v.move(to: CGPoint(x: size.width * f, y: 0))
            v.addLine(to: CGPoint(x: size.width * f, y: size.height))
            context.stroke(v, with: .color(.white.opacity(0.08)), lineWidth: 1)
        }

        var diag = Path()
        diag.move(to: CGPoint(x: 0, y: size.height))
        diag.addLine(to: CGPoint(x: size.width, y: 0))
        context.stroke(diag, with: .color(.white.opacity(0.14)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
    }

    private func drawMonotoneCurve(in context: inout GraphicsContext, size: CGSize) {
        let pts = toneCurve.points.sorted { $0.x < $1.x }
        guard pts.count >= 2 else { return }

        let spline = MonotoneCubicSpline(points: pts)
        let samples = 128
        var path = Path()
        for i in 0...samples {
            let x = Double(i) / Double(samples)
            let y = spline.evaluate(at: x)
            let pt = CGPoint(x: CGFloat(x) * size.width, y: CGFloat(1.0 - y) * size.height)
            if i == 0 {
                path.move(to: pt)
            } else {
                path.addLine(to: pt)
            }
        }
        context.stroke(path, with: .color(Color.white.opacity(0.9)), lineWidth: 1.75)
    }

    private func drawControlPoints(in context: inout GraphicsContext, size: CGSize) {
        for (idx, pt) in toneCurve.points.enumerated() {
            let center = viewPoint(for: pt, size: size)
            let isSelected = idx == activeIndex
            let r: CGFloat = isSelected ? 4.5 : 3.75
            let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
            context.fill(Path(ellipseIn: rect), with: .color(isSelected ? DevelopTheme.accent : .white))
            context.stroke(Path(ellipseIn: rect), with: .color(.black.opacity(0.75)), lineWidth: 1.2)
        }
    }
}

/// Fritsch-Carlson monotone cubic Hermite interpolation over sorted CurvePoints in 0...1.
struct MonotoneCubicSpline {
    private let xs: [Double]
    private let ys: [Double]
    private let tangents: [Double]

    init(points: [CurvePoint]) {
        let sorted = points.sorted { $0.x < $1.x }
        self.xs = sorted.map(\.x)
        self.ys = sorted.map(\.y)

        let n = sorted.count
        guard n >= 2 else {
            self.tangents = Array(repeating: 0, count: n)
            return
        }

        var d = [Double](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) {
            let dx = xs[i + 1] - xs[i]
            d[i] = dx > 1e-9 ? (ys[i + 1] - ys[i]) / dx : 0
        }

        var m = [Double](repeating: 0, count: n)
        m[0] = d[0]
        m[n - 1] = d[n - 2]
        if n > 2 {
            for i in 1..<(n - 1) {
                if d[i - 1] * d[i] <= 0 {
                    m[i] = 0
                } else {
                    m[i] = (d[i - 1] + d[i]) * 0.5
                }
            }
        }

        for i in 0..<(n - 1) {
            if abs(d[i]) < 1e-12 {
                m[i] = 0
                m[i + 1] = 0
            } else {
                let a = m[i] / d[i]
                let b = m[i + 1] / d[i]
                let sumSq = a * a + b * b
                if sumSq > 9.0 {
                    let t = 3.0 / sqrt(sumSq)
                    m[i] = t * a * d[i]
                    m[i + 1] = t * b * d[i]
                }
            }
        }

        self.tangents = m
    }

    func evaluate(at x: Double) -> Double {
        guard !xs.isEmpty else { return x }
        if x <= xs[0] { return min(max(ys[0], 0), 1) }
        if x >= xs[xs.count - 1] { return min(max(ys[ys.count - 1], 0), 1) }

        var idx = 0
        for i in 0..<(xs.count - 1) {
            if x >= xs[i] && x <= xs[i + 1] {
                idx = i
                break
            }
        }

        let h = xs[idx + 1] - xs[idx]
        guard h > 1e-9 else { return min(max(ys[idx], 0), 1) }
        let t = (x - xs[idx]) / h
        let t2 = t * t
        let t3 = t2 * t

        let h00 = 2 * t3 - 3 * t2 + 1
        let h10 = t3 - 2 * t2 + t
        let h01 = -2 * t3 + 3 * t2
        let h11 = t3 - t2

        let y = h00 * ys[idx] + h10 * h * tangents[idx] + h01 * ys[idx + 1] + h11 * h * tangents[idx + 1]
        return min(max(y, 0), 1)
    }
}
