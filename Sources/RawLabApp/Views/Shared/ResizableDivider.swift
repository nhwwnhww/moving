import AppKit
import DevelopPanels
import SwiftUI

enum ResizableAxis {
    case horizontal
    case vertical
}

/// Lightweight custom splitter bar avoiding SwiftUI `HSplitView`/`VSplitView` dynamic show/hide glitches.
/// Switches `NSCursor` cleanly on hover/drag and clamps the bound dimension to `range`.
struct ResizableDivider: View {
    private enum Layout {
        static let hitThickness: CGFloat = 6
        static let visualThickness: CGFloat = 1
        static let activeThickness: CGFloat = 2
    }

    let axis: ResizableAxis
    @Binding var value: Double
    let range: ClosedRange<Double>
    var invertDelta: Bool = false

    @State private var isHovering = false
    @State private var isDragging = false
    @State private var dragStartValue: Double?
    @State private var isCursorPushed = false

    private var isActive: Bool { isHovering || isDragging }

    var body: some View {
        ZStack {
            Rectangle()
                .fill(Color.clear)
            Rectangle()
                .fill(isActive ? DevelopTheme.accent : DevelopTheme.divider)
                .frame(
                    width: axis == .horizontal ? (isActive ? Layout.activeThickness : Layout.visualThickness) : nil,
                    height: axis == .vertical ? (isActive ? Layout.activeThickness : Layout.visualThickness) : nil
                )
        }
        .frame(
            width: axis == .horizontal ? Layout.hitThickness : nil,
            height: axis == .vertical ? Layout.hitThickness : nil
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
            syncCursorState()
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { drag in
                    if !isDragging {
                        isDragging = true
                        dragStartValue = Self.clamped(value, to: range)
                        syncCursorState()
                    }
                    let start = dragStartValue ?? Self.clamped(value, to: range)
                    let rawDelta = axis == .horizontal ? Double(drag.translation.width) : Double(drag.translation.height)
                    let signedDelta = invertDelta ? -rawDelta : rawDelta
                    value = Self.clamped(start + signedDelta, to: range)
                }
                .onEnded { _ in
                    isDragging = false
                    dragStartValue = nil
                    syncCursorState()
                }
        )
        .onDisappear {
            popCursorIfNeeded()
        }
    }

    private func syncCursorState() {
        let wantsCursor = isHovering || isDragging
        if wantsCursor && !isCursorPushed {
            let cursor: NSCursor = axis == .horizontal ? .resizeLeftRight : .resizeUpDown
            cursor.push()
            isCursorPushed = true
        } else if !wantsCursor && isCursorPushed {
            NSCursor.pop()
            isCursorPushed = false
        }
    }

    private func popCursorIfNeeded() {
        if isCursorPushed {
            NSCursor.pop()
            isCursorPushed = false
        }
    }

    private static func clamped(_ candidate: Double, to range: ClosedRange<Double>) -> Double {
        guard candidate.isFinite else { return range.lowerBound }
        return min(max(candidate, range.lowerBound), range.upperBound)
    }
}
