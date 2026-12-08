import SwiftUI

/// Shared horizontal bottom strip container used by Photo `FilmstripView` and Video `VideoClipsStripView`.
struct MediaStripContainer<Item: Identifiable, Cell: View>: View where Item.ID == UUID {
    static var defaultHeight: CGFloat { 102 }

    let items: [Item]
    let activeID: UUID?
    let height: CGFloat
    @ViewBuilder let cell: (Item) -> Cell

    init(
        items: [Item],
        activeID: UUID?,
        height: CGFloat = MediaStripContainer.defaultHeight,
        @ViewBuilder cell: @escaping (Item) -> Cell
    ) {
        self.items = items
        self.activeID = activeID
        self.height = height
        self.cell = cell
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: true) {
                LazyHStack(spacing: 8) {
                    ForEach(items) { item in
                        cell(item)
                            .id(item.id)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .onChange(of: activeID) { _, newID in
                if let newID {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        proxy.scrollTo(newID, anchor: .center)
                    }
                }
            }
        }
        .frame(height: height)
        .background(Color(white: 0.14))
        .overlay(
            Rectangle()
                .frame(height: 1)
                .foregroundColor(Color(white: 0.08)),
            alignment: .top
        )
    }
}
