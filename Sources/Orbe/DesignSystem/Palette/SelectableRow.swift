import SwiftUI

/// 選択可能な行の共通表現（§5「選択は tint 塗り」）。
/// - selected: `selectionFill` の淡塗り（radius 8）
/// ホバーは独立着色せず、開始のみ `onHoverEnter` で通知する（呼び出し側が `selected` を追従させる）。
/// これにより着色行は常に `selected` の 1 つに保たれる。
/// Palette 行が共有する土台。行密度は §5 Palette row 契約（padding 5×10・radius 8）。
struct SelectableRow<Content: View>: View {
  let selected: Bool
  let action: () -> Void
  /// ホバー開始（enter）のみ通知する。終了では何もしない（選択はその行に残す）。
  var onHoverEnter: () -> Void = {}
  /// ホバー中だけ行末に出す操作。行本体のタップ領域の外に置き、操作のタップが行の確定へ抜けない。
  var trailingHoverActions: AnyView?
  @ViewBuilder let content: () -> Content

  /// 外側余白を含む行全体でのホバー。子へは `paletteRowHovered` で届ける。
  @State private var isHovered = false

  private static var horizontalPadding: CGFloat { Theme.Space.step + Theme.Space.hair }

  var body: some View {
    HStack(spacing: 0) {
      content()
        .padding(.vertical, 5)
        .padding(.leading, Self.horizontalPadding)
        .padding(.trailing, showsTrailingActions ? 0 : Self.horizontalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
      if showsTrailingActions, let trailingHoverActions {
        trailingHoverActions
          .padding(.trailing, Self.horizontalPadding)
      }
    }
    .environment(\.paletteRowSelected, selected)
    .environment(\.paletteRowHovered, isHovered)
    .background(
      RoundedRectangle(cornerRadius: Theme.Radius.row)
        .fill(rowFill)
    )
    .onHover { hovering in
      isHovered = hovering
      if hovering { onHoverEnter() }
    }
  }

  private var showsTrailingActions: Bool { isHovered && trailingHoverActions != nil }

  private var rowFill: Color {
    selected ? Color.theme.selectionFill : .clear
  }
}
