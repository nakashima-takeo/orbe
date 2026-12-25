import SwiftUI

struct SelectableRow<Content: View>: View {
  let selected: Bool
  let action: () -> Void
  var onHoverEnter: () -> Void = {}
  var trailingHoverActions: AnyView?
  @ViewBuilder let content: () -> Content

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
