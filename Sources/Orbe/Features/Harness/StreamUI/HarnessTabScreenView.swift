import SwiftUI

/// ハーネスタブのルート画面。6 状態切替・上部バナー・子セッションパンくず・1 セッションストリーム・
/// 下部の浮遊コンポーザーカードを束ねる。カード直結ポップオーバーのアンカーはこのルートの座標空間で測る。
/// 透過背景（`translucency.baseFill`）はこのルート 1 箇所のみに敷き、二重 veil を避ける。
struct HarnessTabScreenView: View {
  let model: HarnessStreamModel

  @Environment(\.chromeTranslucency) private var translucency

  var body: some View {
    VStack(spacing: 0) {
      switch model.screenMode {
      case .statePanel(let panelKind):
        HarnessTabStateView(kind: panelKind, actions: model.actions)
          .background {
            HarnessFocusRegionAnchor(
              region: .statePanel, focusCoordinator: model.focusCoordinator)
          }
      case .stream(let banner):
        if let banner = banner ?? model.transientHandoffBanner {
          HarnessStreamBannerView(
            banner: banner, actions: model.actions,
            onDismissTransientError: { model.clearTransientHandoffError() }
          )
          .background {
            HarnessFocusRegionAnchor(region: .banner, focusCoordinator: model.focusCoordinator)
          }
        }
        if !model.breadcrumbs.isEmpty {
          HarnessBreadcrumbBar(crumbs: model.breadcrumbs) { target in
            model.inspectSession(target)
          }
        }
        HarnessSessionStreamView(data: model.makeSessionStreamData())
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .overlay(alignment: .trailing) {
            HarnessTurnSpineOverlayView(
              spine: model.turnSpine,
              isStaticPreview: model.previewNow != nil,
              onSelectTurn: { model.jumpToTurn(index: $0) })
          }
          .background {
            HarnessFocusRegionAnchor(region: .stream, focusCoordinator: model.focusCoordinator)
          }
        HarnessComposerCardView(
          composer: model.composer, inquiryDock: model.inquiryDock, stream: model
        )
        .zIndex(2)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(translucency.baseFill)
    .coordinateSpace(.harnessScreen)
  }
}
