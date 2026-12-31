import SwiftUI

extension PaletteCard {
  func combinedBodyView(_ customBody: AnyView, maxHeight: CGFloat) -> some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          rowStackView
            .padding(.horizontal, Self.listPadding)
            .padding(.top, Self.listPadding)
          customBody
            .environment(\.paletteFocusToken, model.focusToken)
            .id(PaletteRowScroll.customBodyID)
        }
      }
      .frame(maxHeight: maxHeight)
      .fixedSize(horizontal: false, vertical: true)
      .clipped()
      .scrollIndicators(.automatic)
      .modifier(rowScroll(proxy, maxHeight: maxHeight))
    }
  }

  func rowScroll(_ proxy: ScrollViewProxy, maxHeight: CGFloat) -> PaletteRowScroll {
    PaletteRowScroll(
      proxy: proxy,
      target: .init(
        selected: model.selected, maxHeight: maxHeight, edgeRequest: model.scrollEdgeRequest))
  }
}

struct PaletteRowScroll: ViewModifier {
  static let customBodyID = "palette-custom-body"

  struct Target: Equatable {
    var selected: Int
    var maxHeight: CGFloat
    var edgeRequest: PaletteModel.ScrollEdgeRequest?
  }

  let proxy: ScrollViewProxy
  let target: Target

  func body(content: Content) -> some View {
    content
      .onChange(of: target) { old, new in
        scroll(to: new, edge: new.edgeRequest == old.edgeRequest ? nil : new.edgeRequest?.edge)
      }
      .onAppear { scroll(to: target, edge: target.edgeRequest?.edge) }
  }

  private func scroll(to target: Target, edge: PaletteModel.ScrollEdge?) {
    switch edge {
    case .top: proxy.scrollTo(0, anchor: .top)
    case .customBodyTop: proxy.scrollTo(Self.customBodyID, anchor: .top)
    case .bottom: proxy.scrollTo(Self.customBodyID, anchor: .bottom)
    case nil: proxy.scrollTo(target.selected)
    }
  }
}
