import SwiftUI

/// `PaletteCard` の `rows`＋`customBody` 併存本文と競合なし段階スクロール。
extension PaletteCard {
  private static let customBodyScrollID = "palette-custom-body"

  private struct CombinedScrollState: Equatable {
    var selected: Int
    var maxHeight: CGFloat
    var edgeRequest: PaletteModel.ScrollEdgeRequest?
  }

  private func combinedScrollState(maxHeight: CGFloat) -> CombinedScrollState {
    CombinedScrollState(
      selected: model.selected,
      maxHeight: maxHeight,
      edgeRequest: model.scrollEdgeRequest)
  }

  private func applyScrollEdge(_ edge: PaletteModel.ScrollEdge, proxy: ScrollViewProxy) {
    switch edge {
    case .top:
      proxy.scrollTo(0, anchor: .top)
    case .customBodyTop:
      proxy.scrollTo(Self.customBodyScrollID, anchor: .top)
    case .bottom:
      proxy.scrollTo(Self.customBodyScrollID, anchor: .bottom)
    }
  }

  func combinedBodyView(_ customBody: AnyView, maxHeight: CGFloat) -> some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          rowStackView
            .padding(.horizontal, Self.listPadding)
            .padding(.top, Self.listPadding)
          customBody
            .environment(\.paletteFocusToken, model.focusToken)
            .id(Self.customBodyScrollID)
        }
      }
      .frame(maxHeight: maxHeight)
      .fixedSize(horizontal: false, vertical: true)
      .clipped()
      .scrollIndicators(.automatic)
      .onChange(of: combinedScrollState(maxHeight: maxHeight)) { old, new in
        if let request = new.edgeRequest, request != old.edgeRequest {
          applyScrollEdge(request.edge, proxy: proxy)
        } else {
          proxy.scrollTo(new.selected)
        }
      }
      .onAppear {
        if let request = model.scrollEdgeRequest {
          applyScrollEdge(request.edge, proxy: proxy)
        } else {
          proxy.scrollTo(model.selected)
        }
      }
    }
  }
}
