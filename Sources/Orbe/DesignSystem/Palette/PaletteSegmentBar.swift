import SwiftUI

/// パレット上部に置く全幅セグメントバーの共有部品（通知音サブパレット・エージェント起動コマンド編集画面）。
/// 地は 2 段目タブ行と同じ `tabRowBg`、選択は他のパレット行と同じ `selectionFill`。
/// `ForEach` へは値で渡し、配列が縮む更新パスでも添字の範囲外アクセスを起こさない。
struct PaletteSegmentBar<Item: Identifiable, Label: View>: View {
  let items: [Item]
  let isActive: (Item) -> Bool
  let onSelect: (Int, Item) -> Void
  @ViewBuilder let label: (Item, Bool) -> Label

  /// セグメント外枠 9 / セグメント 6。`Theme.Radius` の格子（3/4/8/10/12/16）に無い固有の実寸。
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
