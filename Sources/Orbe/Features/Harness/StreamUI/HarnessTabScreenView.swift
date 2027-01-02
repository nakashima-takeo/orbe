import SwiftUI

struct HarnessTabScreenView: View {
  let model: HarnessStreamModel

  @Environment(\.chromeTranslucency) private var translucency
  @Environment(\.localization) private var localization
  @Environment(\.harnessLinkHover) private var harnessLinkHover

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
    .environment(\.harnessDisplayNow, model.previewNow)
    .background(translucency.baseFill)
    .coordinateSpace(.harnessScreen)
  }

  private var composeScreen: some View {
    let showsHome = model.home?.isPresented == true
    let layout =
      showsHome ? AnyLayout(HomeScreenLayout()) : AnyLayout(VStackLayout(spacing: 0))
    return layout {
      if model.screenMode.isStream {
        streamRegion(banner: model.displayedBanner)
      } else {
        if let banner = model.displayedBanner {
          bannerView(banner)
            .layoutValue(key: HomeScreenLayout.Slot.self, value: .top)
        }
        if showsHome {
          HomeMarkView()
            .padding(.bottom, Theme.Layout.homeMarkBottomGap)
        } else {
          Spacer(minLength: Theme.Layout.harnessDraftMinVerticalPad)
          Text(localization.string(.harnessDraftHeading))
            .font(Font.theme.harnessDraftHeading)
            .foregroundStyle(Color.theme.textPrimary)
            .padding(.bottom, Theme.Layout.harnessDraftHeadingGap)
        }
      }
      HarnessComposerCardView(
        composer: model.composer, inquiryDock: model.inquiryDock, stream: model
      )
      .homeExitMotion(.composer, of: model.home)
      .zIndex(2)
      if model.isDraft {
        if !showsHome || model.displayedBanner == nil {
          HarnessDraftAdapterNoticeView(model: model)
        }
        if !showsHome {
          Spacer(minLength: Theme.Layout.harnessDraftMinVerticalPad)
          Color.clear.frame(maxHeight: Theme.Layout.harnessDraftVisualBalanceOffset)
        }
      }
      if let home = model.home, home.isPresented {
        HomeTipsView(home: home, composer: model.composer)
          .layoutValue(key: HomeScreenLayout.Slot.self, value: .bottom)
      }
    }
    .background {
      if let home = model.home, let card = home.exitOrigin?.card {
        HomeLeavingBackdrop(home: home, card: card)
      }
    }
    .overlayPreferenceValue(HarnessComposerInputAnchorKey.self) { anchor in
      GeometryReader { proxy in
        slashPopupLayer(
          placement: anchor.flatMap {
            HarnessSlashPopupPlacement.make(
              input: proxy[$0], screenHeight: proxy.size.height, opensBelow: model.isDraft)
          },
          hasAnchor: anchor != nil)
      }
    }
  }

  private func bannerView(_ banner: HarnessStreamBanner) -> some View {
    HarnessStreamBannerView(
      banner: banner, actions: model.actions,
      canRetryFreshSubmit: { model.canRetryFreshInput },
      onRetryFreshSubmit: { model.retryFreshInput() },
      onDismiss: { action in
        switch action {
        case .dismissTransientError: model.clearTransientHandoffError()
        case .returnToDraft: model.returnToDraft()
        case .dismissExhaustedStopBanner: model.dismissExhaustedStopBanner()
        case .dismissNextTurnFailure: model.dismissNextTurnFailure()
        }
      },
      onInterrupt: { model.interruptConversation() },
      onInspectSession: { model.inspectSession($0) }
    )
    .background {
      HarnessFocusRegionAnchor(region: .banner, focusCoordinator: model.focusCoordinator)
    }
  }

  @ViewBuilder
  private func streamRegion(banner: HarnessStreamBanner?) -> some View {
    if let banner {
      bannerView(banner)
    }
    if !model.breadcrumbs.isEmpty {
      HarnessBreadcrumbBar(crumbs: model.breadcrumbs) { target in
        model.inspectSession(target)
      }
    }
    HarnessSessionStreamView(data: model.makeSessionStreamData(), liveStream: model)
      .homeExitMotion(.stream, of: model.home)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .overlay(alignment: .topTrailing) {
        HarnessStreamSearchBarView(stream: model)
      }
      .overlay(alignment: .trailing) {
        HarnessTurnSpineOverlayView(
          spine: model.turnSpine,
          isStaticPreview: model.previewNow != nil,
          onSelectTurn: { model.jumpToTurn(index: $0) })
      }
      .background {
        HarnessFocusRegionAnchor(region: .stream, focusCoordinator: model.focusCoordinator)
      }
      .zIndex(model.home == nil ? 0 : 3)
  }

  @ViewBuilder
  private func slashPopupLayer(placement: HarnessSlashPopupPlacement?, hasAnchor: Bool) -> some View
  {
    Color.clear
      .allowsHitTesting(false)
      .onChange(of: hasAnchor && placement == nil, initial: true) { _, suppressed in
        model.composer.setSlashPopupDisplaySuppressed(suppressed)
      }
      .onChange(of: placement != nil, initial: true) { _, visible in
        harnessLinkHover?.setSlashPopupVisible(visible)
      }
      .onDisappear {
        harnessLinkHover?.setSlashPopupVisible(false)
      }
    if let placement {
      HarnessSlashPopupView(model: model.composer, maxHeight: placement.maxHeight)
        .frame(
          width: placement.frame.width, height: placement.frame.height,
          alignment: placement.alignment
        )
        .offset(x: placement.frame.minX, y: placement.frame.minY)
    }
  }
}

struct HarnessComposerInputAnchorKey: PreferenceKey {
  static let defaultValue: Anchor<CGRect>? = nil

  static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
    value = value ?? nextValue()
  }
}
