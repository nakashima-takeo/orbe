import SwiftUI

struct SelectableRow<Content: View>: View {
  let selected: Bool
  var cornerRadius = Theme.Radius.row
  let action: () -> Void
  var onHoverEnter: () -> Void = {}
  var trailingHoverActions: AnyView?
  @ViewBuilder let content: () -> Content

  @State private var isHovered = false

  private static var horizontalPadding: CGFloat { Theme.Space.step + Theme.Space.hair }
  private static var verticalPadding: CGFloat { 5 }

  var body: some View {
    content()
      .padding(.vertical, Self.verticalPadding)
      .padding(.horizontal, Self.horizontalPadding)
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
      .onTapGesture(perform: action)
      .overlay(alignment: .topTrailing) {
        if isHovered, let trailingHoverActions {
          trailingHoverActions
            .contentShape(Rectangle())
            .onTapGesture {}
            .padding(.top, Self.verticalPadding)
            .padding(.trailing, Self.horizontalPadding)
        }
      }
      .environment(\.paletteRowSelected, selected)
      .environment(\.paletteRowHovered, isHovered)
      .background(
        RoundedRectangle(cornerRadius: cornerRadius)
          .fill(rowFill)
      )
      .onHover { hovering in
        isHovered = hovering
        if hovering { onHoverEnter() }
      }
  }

  private var rowFill: Color {
    selected ? Color.theme.selectionFill : .clear
  }
}
