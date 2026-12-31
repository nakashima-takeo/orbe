import SwiftUI

extension PaletteCard {
  private static let sidePaneBodyHeight: CGFloat = 364
  private static let sidePaneListRatio: CGFloat = 436 / PaletteOverlay.sidePaneCardWidth
  private static let sidePaneRowSpacing: CGFloat = 1
  private static let sidePaneRowRadius: CGFloat = 7

  func sidePaneBodyView(
    _ pane: @escaping (_ selected: Int) -> AnyView, maxHeight: CGFloat
  ) -> some View {
    let height = min(Self.sidePaneBodyHeight, maxHeight)
    return GeometryReader { geo in
      HStack(spacing: 0) {
        sidePaneList(maxHeight: height)
          .frame(width: geo.size.width * Self.sidePaneListRatio)
        Rectangle().fill(Color.theme.surface1).frame(width: Theme.Stroke.hairline)
        pane(model.selected)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .frame(height: height)
  }

  private func sidePaneList(maxHeight: CGFloat) -> some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: Self.sidePaneRowSpacing) {
          ForEach(Array(model.rows.enumerated()), id: \.offset) { i, row in
            rowView(i, row, cornerRadius: Self.sidePaneRowRadius)
              .id(i)
          }
        }
      }
      .scrollIndicators(.automatic)
      .modifier(rowScroll(proxy, maxHeight: maxHeight))
      .padding(Self.listPadding)
    }
  }
}
