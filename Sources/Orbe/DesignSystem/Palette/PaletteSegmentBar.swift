import SwiftUI

struct PaletteSegmentBar<Item: Identifiable, Label: View>: View {
  let items: [Item]
  let isActive: (Item) -> Bool
  let onSelect: (Int, Item) -> Void
  @ViewBuilder let label: (Item, Bool) -> Label

  private let rowRadius: CGFloat = 9
  private let itemRadius: CGFloat = 6

  var body: some View {
    HStack(spacing: Theme.Space.tick) {
      ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
        let active = isActive(item)
        label(item, active)
          .font(Font.theme.chrome)
          .foregroundStyle(active ? Color.theme.textPrimary : Color.theme.textMuted)
          .frame(maxWidth: .infinity)
          .padding(.vertical, 5)
          .background(
            RoundedRectangle(cornerRadius: itemRadius)
              .fill(active ? Color.theme.selectionFill : Color.clear)
          )
          .contentShape(Rectangle())
          .onTapGesture { onSelect(index, item) }
      }
    }
    .padding(Theme.Space.tick)
    .background(RoundedRectangle(cornerRadius: rowRadius).fill(Color.theme.tabRowBg))
  }
}
