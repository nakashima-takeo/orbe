import SwiftUI

/// ハーネスタブのルート画面。6 状態切替・上部バナー・子セッションパンくず・1 セッションストリーム・確認ドックとフッターを束ねる。
/// 透過背景（`translucency.baseFill`）はこのルート 1 箇所のみに敷き、二重 veil を避ける。
struct HarnessTabScreenView<Dock: View, Footer: View>: View {
  let model: HarnessStreamModel
  private let dock: () -> Dock
  private let footer: () -> Footer

  @Environment(\.chromeTranslucency) private var translucency

  init(
    model: HarnessStreamModel,
    @ViewBuilder dock: @escaping () -> Dock,
    @ViewBuilder footer: @escaping () -> Footer
  ) {
    self.model = model
    self.dock = dock
    self.footer = footer
  }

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
        if let banner {
          HarnessStreamBannerView(banner: banner, actions: model.actions)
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
          .background {
            HarnessFocusRegionAnchor(region: .stream, focusCoordinator: model.focusCoordinator)
          }
      }
      dock()
      footer()
        .zIndex(2)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(translucency.baseFill)
  }
}

extension HarnessTabScreenView where Dock == EmptyView, Footer == EmptyView {
  init(model: HarnessStreamModel) {
    self.init(model: model, dock: { EmptyView() }, footer: { EmptyView() })
  }
}
