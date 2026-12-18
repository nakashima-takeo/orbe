import SwiftUI

/// ハーネスタブのルート画面。中央状態パネルか、ドラフトとストリームが共有する単一の骨格
/// （上側領域・浮遊コンポーザーカード・ドラフトの下側領域）を描く。ドラフトとストリームでカードを同じ構造位置に置き、
/// 切替で入力欄（取り消し履歴・キャレット・焦点）を作り直さない。`/` 補完とカード直結ポップオーバーの
/// アンカーはこのルートの座標空間で測る。透過背景（`translucency.baseFill`）はこのルート 1 箇所のみに敷く。
struct HarnessTabScreenView: View {
  let model: HarnessStreamModel

  @Environment(\.chromeTranslucency) private var translucency
  @Environment(\.localization) private var localization

  var body: some View {
    Group {
      if case .statePanel(let panelKind) = model.screenMode {
        HarnessTabStateView(kind: panelKind, actions: model.actions)
          .background {
            HarnessFocusRegionAnchor(
              region: .statePanel, focusCoordinator: model.focusCoordinator)
          }
      } else {
        composeScreen
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(translucency.baseFill)
    .coordinateSpace(.harnessScreen)
  }

  private var composeScreen: some View {
    VStack(spacing: 0) {
      if case .stream(let connectionBanner) = model.screenMode {
        streamRegion(banner: connectionBanner ?? model.transientHandoffBanner)
      } else {
        Spacer(minLength: Theme.Layout.harnessDraftMinVerticalPad)
        Text(localization.string(.harnessDraftHeading))
          .font(Font.theme.harnessDraftHeading)
          .foregroundStyle(Color.theme.textPrimary)
          .padding(.bottom, Theme.Layout.harnessDraftHeadingGap)
      }
      HarnessComposerCardView(
        composer: model.composer, inquiryDock: model.inquiryDock, stream: model
      )
      .zIndex(2)
      if model.isDraft {
        HarnessDraftFooterControlsView(model: model)
        Spacer(minLength: Theme.Layout.harnessDraftMinVerticalPad)
        Color.clear.frame(maxHeight: Theme.Layout.harnessDraftVisualBalanceOffset)
      }
    }
    .overlayPreferenceValue(HarnessComposerInputAnchorKey.self) { anchor in
      if let anchor {
        GeometryReader { proxy in
          slashPopup(input: proxy[anchor], screenHeight: proxy.size.height)
        }
      }
    }
  }

  @ViewBuilder
  private func streamRegion(banner: HarnessStreamBanner?) -> some View {
    if let banner {
      HarnessStreamBannerView(
        banner: banner, actions: model.actions, composer: model.composer,
        onRetryFreshSubmit: { model.submitComposer() },
        onDismiss: { action in
          switch action {
          case .dismissTransientError: model.clearTransientHandoffError()
          case .returnToDraft: model.returnToDraft()
          }
        }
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
  }

  /// `/` 補完。ドラフトはカード直下へ下向きに、ストリームは入力欄の直上へ上向きに出し、残りの高さで縮める。
  /// 残りの高さが最小値に満たない窓では描かない（空の枠を残さない）。
  @ViewBuilder
  private func slashPopup(input: CGRect, screenHeight: CGFloat) -> some View {
    let minHeight = Theme.Layout.harnessSlashMinDisplayHeight
    if model.isDraft {
      let inset = Theme.Stroke.hairline
      let available = screenHeight - input.maxY - Theme.Space.note - Theme.Space.beat
      if available >= minHeight {
        HarnessSlashPopupView(
          model: model.composer, maxHeight: min(Theme.Layout.harnessSlashMaxHeight, available)
        )
        .frame(width: max(0, input.width - inset * 2), alignment: .topLeading)
        .offset(x: input.minX + inset, y: input.maxY + Theme.Space.note)
      }
    } else {
      let available = input.minY - Theme.Space.note - Theme.Space.step
      if available >= minHeight {
        HarnessSlashPopupView(
          model: model.composer, maxHeight: min(Theme.Layout.harnessSlashMaxHeight, available)
        )
        .padding(.bottom, Theme.Space.note)
        .frame(width: input.width, height: max(0, input.minY), alignment: .bottom)
        .offset(x: input.minX)
      }
    }
  }
}

/// `/` 補完を開いている入力欄（ドラフトではカード外枠）の外接矩形。画面ルートで補完を重ねる位置合わせに使う。
struct HarnessComposerInputAnchorKey: PreferenceKey {
  static let defaultValue: Anchor<CGRect>? = nil

  static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
    value = value ?? nextValue()
  }
}
