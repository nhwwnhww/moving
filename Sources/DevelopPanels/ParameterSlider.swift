import AppKit
import SwiftUI

public enum SliderScale {
    case linear
    case logarithmic

    public func fraction(for value: Double, in range: ClosedRange<Double>) -> Double {
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        switch self {
        case .linear:
            let span = range.upperBound - range.lowerBound
            guard span > 0 else { return 0 }
            return (clamped - range.lowerBound) / span
        case .logarithmic:
            let lo = log(max(range.lowerBound, 1e-6))
            let hi = log(max(range.upperBound, 1e-6))
            guard hi > lo else { return 0 }
            return (log(max(clamped, 1e-6)) - lo) / (hi - lo)
        }
    }

    public func value(for fraction: Double, in range: ClosedRange<Double>) -> Double {
        let f = min(max(fraction, 0), 1)
        switch self {
        case .linear:
            return range.lowerBound + f * (range.upperBound - range.lowerBound)
        case .logarithmic:
            let lo = log(max(range.lowerBound, 1e-6))
            let hi = log(max(range.upperBound, 1e-6))
            return exp(lo + f * (hi - lo))
        }
    }
}

public struct ParameterSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let defaultValue: Double
    var step: Double = 1.0
    var decimals: Int = 0
    var unitSuffix: String = ""
    var showPlusSign: Bool = false
    var scale: SliderScale = .linear
    var trackGradient: LinearGradient? = nil
    var onReset: (() -> Void)? = nil
    let onEditingChanged: (Bool) -> Void

    public init(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        defaultValue: Double,
        step: Double = 1.0,
        decimals: Int = 0,
        unitSuffix: String = "",
        showPlusSign: Bool = false,
        scale: SliderScale = .linear,
        trackGradient: LinearGradient? = nil,
        onReset: (() -> Void)? = nil,
        onEditingChanged: @escaping (Bool) -> Void
    ) {
        self.title = title
        self._value = value
        self.range = range
        self.defaultValue = defaultValue
        self.step = step
        self.decimals = decimals
        self.unitSuffix = unitSuffix
        self.showPlusSign = showPlusSign
        self.scale = scale
        self.trackGradient = trackGradient
        self.onReset = onReset
        self.onEditingChanged = onEditingChanged
    }

    @State private var isDragging = false
    @State private var dragStartFraction: Double = 0
    @State private var dragLastTranslationX: CGFloat = 0
    @State private var accumulatedFractionDelta: Double = 0

    @State private var isEditingText = false
    @State private var textBuffer = ""
    @FocusState private var isFieldFocused: Bool

    @State private var lastTrackTapTime: TimeInterval = 0
    @State private var lastTrackTapX: CGFloat = 0

    public var body: some View {
        VStack(spacing: 3) {
            HStack(spacing: 6) {
                Text(title)
                    .font(DevelopTheme.labelFont)
                    .foregroundStyle(isAtDefault ? DevelopTheme.labelSecondary : DevelopTheme.labelPrimary)
                    .lineLimit(1)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        resetToDefault()
                    }
                    .help("Double-click to reset \(title)")

                Spacer(minLength: 4)

                Group {
                    if isEditingText {
                        TextField("", text: $textBuffer)
                            .textFieldStyle(.plain)
                            .font(DevelopTheme.valueFont)
                            .foregroundStyle(DevelopTheme.labelPrimary)
                            .multilineTextAlignment(.trailing)
                            .focused($isFieldFocused)
                            .frame(width: 56)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(DevelopTheme.fieldBackground)
                            .overlay(
                                RoundedRectangle(cornerRadius: 3)
                                    .stroke(DevelopTheme.accent, lineWidth: 1)
                            )
                            .onSubmit {
                                commitTextEdit()
                            }
                            .onExitCommand {
                                isEditingText = false
                                isFieldFocused = false
                            }
                            .onChange(of: isFieldFocused) { _, focused in
                                if !focused && isEditingText {
                                    commitTextEdit()
                                }
                            }
                    } else {
                        Text(formattedValue)
                            .font(DevelopTheme.valueFont)
                            .foregroundStyle(isAtDefault ? DevelopTheme.labelSecondary : DevelopTheme.labelPrimary)
                            .frame(minWidth: 46, alignment: .trailing)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.clear)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) {
                                resetToDefault()
                            }
                            .onTapGesture(count: 1) {
                                beginTextEdit()
                            }
                            .help("Click to edit, double-click to reset")
                    }
                }
            }

            GeometryReader { geo in
                let width = max(geo.size.width, 1)
                let thumbSize: CGFloat = 10
                let usableWidth = max(width - thumbSize, 1)
                let fraction = scale.fraction(for: value, in: range)
                let thumbCenterX = thumbSize / 2 + CGFloat(fraction) * usableWidth

                ZStack(alignment: .leading) {
                    // Track background
                    Capsule()
                        .fill(trackGradient.map { AnyShapeStyle($0) } ?? AnyShapeStyle(DevelopTheme.sliderTrackDefault))
                        .frame(height: trackGradient == nil ? 3 : 5)
                        .overlay(
                            Capsule()
                                .stroke(Color.black.opacity(0.35), lineWidth: trackGradient == nil ? 0 : 0.5)
                        )

                    // Center / origin fill for plain tracks
                    if trackGradient == nil {
                        if range.lowerBound < 0 && range.upperBound > 0 {
                            let zeroFrac = scale.fraction(for: 0, in: range)
                            let zeroX = thumbSize / 2 + CGFloat(zeroFrac) * usableWidth
                            let startX = min(zeroX, thumbCenterX)
                            let span = abs(thumbCenterX - zeroX)
                            Capsule()
                                .fill(DevelopTheme.sliderTrackFill)
                                .frame(width: max(span, 0), height: 3)
                                .offset(x: startX)

                            // Subtle center tick
                            Rectangle()
                                .fill(Color.white.opacity(0.35))
                                .frame(width: 1, height: 7)
                                .offset(x: zeroX - 0.5)
                        } else {
                            Capsule()
                                .fill(DevelopTheme.sliderTrackFill)
                                .frame(width: max(thumbCenterX, 0), height: 3)
                        }
                    }

                    // Thumb
                    Circle()
                        .fill(DevelopTheme.sliderThumb)
                        .frame(width: thumbSize, height: thumbSize)
                        .shadow(color: .black.opacity(0.6), radius: 1.5, x: 0, y: 1)
                        .overlay(
                            Circle()
                                .stroke(Color.black.opacity(0.5), lineWidth: 0.75)
                        )
                        .offset(x: thumbCenterX - thumbSize / 2)
                }
                .frame(height: geo.size.height)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { gesture in
                            if isEditingText {
                                commitTextEdit()
                            }
                            if !isDragging {
                                isDragging = true
                                dragStartFraction = scale.fraction(for: value, in: range)
                                dragLastTranslationX = 0
                                accumulatedFractionDelta = 0
                                onEditingChanged(true)

                                // If user clicked far from thumb on a tap-drag, jump to click location
                                let clickFrac = Double((gesture.startLocation.x - thumbSize / 2) / usableWidth)
                                if abs(clickFrac - dragStartFraction) > 0.03 && abs(gesture.translation.width) < 1.5 {
                                    let clamped = min(max(clickFrac, 0), 1)
                                    dragStartFraction = clamped
                                    let newVal = snapped(scale.value(for: clamped, in: range))
                                    if newVal != value {
                                        value = newVal
                                    }
                                    return
                                }
                            }

                            let deltaX = gesture.translation.width - dragLastTranslationX
                            dragLastTranslationX = gesture.translation.width

                            let isFine = NSEvent.modifierFlags.contains(.option)
                            let sensitivity: Double = isFine ? 0.2 : 1.0
                            accumulatedFractionDelta += (Double(deltaX) / Double(usableWidth)) * sensitivity

                            let targetFrac = min(max(dragStartFraction + accumulatedFractionDelta, 0), 1)
                            let newVal = snapped(scale.value(for: targetFrac, in: range))
                            if newVal != value {
                                value = newVal
                            }
                        }
                        .onEnded { gesture in
                            if isDragging {
                                isDragging = false
                                onEditingChanged(false)
                            }
                            if abs(gesture.translation.width) < 3 && abs(gesture.translation.height) < 3 {
                                let now = CFAbsoluteTimeGetCurrent()
                                if (now - lastTrackTapTime) < 0.32 && abs(gesture.location.x - lastTrackTapX) < 12 {
                                    lastTrackTapTime = 0
                                    resetToDefault()
                                } else {
                                    lastTrackTapTime = now
                                    lastTrackTapX = gesture.location.x
                                }
                            }
                        }
                )
            }
            .frame(height: 14)
        }
    }

    private var isAtDefault: Bool {
        abs(value - defaultValue) < max(step * 0.25, 1e-4)
    }

    private var formattedValue: String {
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        let rounded = abs(clamped) < pow(10, -Double(decimals)) * 0.5 ? 0.0 : clamped
        let numStr = String(format: "%.\(decimals)f", rounded)
        let prefix = (showPlusSign && rounded > 0) ? "+" : ""
        return "\(prefix)\(numStr)\(unitSuffix)"
    }

    private func snapped(_ raw: Double) -> Double {
        let clamped = min(max(raw, range.lowerBound), range.upperBound)
        guard step > 0 else { return clamped }
        let s = (clamped / step).rounded() * step
        return min(max(s, range.lowerBound), range.upperBound)
    }

    private func resetToDefault() {
        if isEditingText {
            isEditingText = false
            isFieldFocused = false
        }
        onEditingChanged(true)
        if let onReset {
            onReset()
        } else {
            value = defaultValue
        }
        onEditingChanged(false)
    }

    private func beginTextEdit() {
        let numStr = String(format: "%.\(decimals)f", value)
        textBuffer = numStr
        isEditingText = true
        DispatchQueue.main.async {
            isFieldFocused = true
        }
    }

    private func commitTextEdit() {
        isEditingText = false
        isFieldFocused = false
        let cleaned = textBuffer
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: unitSuffix, with: "")
        guard let parsed = Double(cleaned) else { return }
        let clamped = snapped(parsed)
        onEditingChanged(true)
        value = clamped
        onEditingChanged(false)
    }
}
