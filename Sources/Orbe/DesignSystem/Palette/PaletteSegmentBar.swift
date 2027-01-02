import SwiftUI

struct PaletteSegmentBar<Item: Identifiable, Label: View>: View {
  let items: [Item]
  let layout: PaletteModel.SegmentLayout
  let isActive: (Item) -> Bool
  let onSelect: (Int, Item) -> Void
  @ViewBuilder let label: (Item, Bool) -> Label

  private let rowRadius: CGFloat = 9
  private let itemRadius: CGFloat = 6

  var body: some View {
    switch layout {
    case .equalWidth:
      HStack(spacing: Theme.Space.tick) {
        segments { label in
          label
            .font(Font.theme.chrome)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
        }
      }
      .padding(Theme.Space.tick)
      .background(RoundedRectangle(cornerRadius: rowRadius).fill(Color.theme.tabRowBg))
    case .leading(let trailing):
      HStack(spacing: Theme.Space.tick) {
        segments { label in
          label
            .font(Font.theme.codeCompact)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 11)
            .frame(height: 24)
        }
        Spacer(minLength: 0)
        trailing?.fixedSize()
      }
    }
  }

  private func segments<Sized: View>(
    @ViewBuilder _ sized: @escaping (Label) -> Sized
  ) -> some View {
    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
      let active = isActive(item)
      sized(label(item, active))
        .foregroundStyle(active ? Color.theme.textPrimary : Color.theme.textMuted)
        .background(
          RoundedRectangle(cornerRadius: itemRadius)
            .fill(active ? Color.theme.selectionFill : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture { onSelect(index, item) }
    }
  }
}
