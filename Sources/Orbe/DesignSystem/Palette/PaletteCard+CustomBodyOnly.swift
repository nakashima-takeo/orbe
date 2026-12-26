import SwiftUI

extension PaletteCard {
  private enum CustomBodyAnchor: Hashable {
    case top
    case bottom
  }

  func customBodyOnlyView(_ customBody: AnyView, maxHeight: CGFloat) -> some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(spacing: 0) {
          Color.clear.frame(height: 0).id(CustomBodyAnchor.top)
          customBody
            .environment(\.paletteFocusToken, model.focusToken)
          Color.clear.frame(height: 0).id(CustomBodyAnchor.bottom)
        }
      }
      .frame(maxHeight: maxHeight)
      .fixedSize(horizontal: false, vertical: true)
      .clipped()
      .scrollIndicators(.automatic)
      .onChange(of: model.scrollEdgeRequest, initial: true) {
        switch model.scrollEdgeRequest?.edge {
        case .top, .customBodyTop: proxy.scrollTo(CustomBodyAnchor.top, anchor: .top)
        case .bottom: proxy.scrollTo(CustomBodyAnchor.bottom, anchor: .bottom)
        case nil: break
        }
      }
    }
  }
}
