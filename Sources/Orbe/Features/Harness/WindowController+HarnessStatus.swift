import AppKit
import SwiftUI

/// ハーネスタブの状態投影・ストリーム UI マウント・`OrbeWindow` イベントフック配線。
extension WindowController {
  func wireHarnessBody(_ body: HarnessTabBody, for tab: WorkspaceTab) {
    body.hostView.isHostOverlayPresented = { [weak self] in
      guard let self else { return false }
      return self.model.overlay != .none || self.browserMode == .full
    }
    body.onCwdSync = { [weak self, weak tab] in self?.syncHarnessCwd(tab) }
    body.onProjectionChange = { [weak self, weak tab] change in
      guard let self, let tab else { return }
      self.handleHarnessProjectionChange(change, for: tab)
    }

    let actions = HarnessStreamActions(
      onRetryConnect: { [weak self, weak tab] in
        guard let self, let tab else { return }
        MainActor.assumeIsolated { self.retryHarnessConnect(for: tab) }
      },
      onOpenAdapterSettings: { [weak self] _ in
        self?.showSettingsPalette()
      }
    )
    let streamModel = MainActor.assumeIsolated {
      HarnessStreamModel(body: body, actions: actions)
    }
    body.onChange = { [weak streamModel] change in
      MainActor.assumeIsolated { streamModel?.handleBodyChange(change) }
    }
    body.onFocusInquiry = { [weak streamModel] sessionId in
      MainActor.assumeIsolated { streamModel?.handleFocusInquiry(sessionId: sessionId) }
    }
    body.hostView.onHarnessKeyEquivalent = { [weak streamModel] event in
      MainActor.assumeIsolated { streamModel?.handleKeyEquivalent(event) ?? false }
    }
    body.hostView.onHarnessKeyDown = { [weak streamModel] event in
      MainActor.assumeIsolated { streamModel?.handleLocalKeyDown(event) ?? false }
    }
    body.hostView.streamModel = streamModel

    let hostingView = NSHostingView(
      rootView: HarnessTabScreenView(model: streamModel)
        .environment(\.chromeTranslucency, chromeTranslucency)
        .environment(\.localization, localization)
        .environment(\.chromeFontResolver, fontResolver)
    )
    body.hostView.setContent(hostingView)
  }

  /// `OrbeWindow.sendEvent` の非変換時 `.keyDown` と `.leftMouseDown` 押下前後フックを配線する。
  func wireHarnessWindowEvents() {
    window.onKeyDown = { [weak self] event in
      guard let self, self.activeHarnessOwnsKeyRouting else { return false }
      return self.activeTab?.harnessBody?.hostView.handleLocalKeyDown(event) ?? false
    }
    window.onWillLeftMouseDown = { [weak self] event in
      guard let self,
        self.model.overlay == .none,
        self.browserMode != .full,
        case .tab(let tab) = self.presentation,
        let host = tab.harnessBody?.hostView,
        !host.isHiddenOrHasHiddenAncestor,
        let hit = self.window.contentView?.hitTest(event.locationInWindow),
        hit === host || hit.isDescendant(of: host)
      else { return nil }
      return { [weak self, weak tab, weak host] in
        guard let self, let tab, let host,
          self.model.overlay == .none,
          self.browserMode != .full,
          case .tab(let active) = self.presentation,
          active === tab,
          !host.isHiddenOrHasHiddenAncestor,
          !host.focusIsInside
        else { return }
        host.focus(in: self.window)
      }
    }
  }

  private func handleHarnessProjectionChange(
    _ change: HarnessTabBody.ProjectionChange,
    for tab: WorkspaceTab
  ) {
    let nextState = change.current?.state
    let stateChanged = change.previousState != nextState
    // 前面タブの同期 done 消費が再入するため、emit を先に確定して履歴順（done → idle）を守る。
    if stateChanged {
      let resolvedMessage = change.current?.message?.resolve(with: localization)
      ControlServer.shared.emit(
        .agentState(tabId: tab.id, state: nextState, message: resolvedMessage, sessionId: nil)
      )
    }
    consumeVisibleTabDone()
    if stateChanged, nextState == "waiting" || nextState == "done",
      let notification = agentNotification(for: tab)
    {
      deliver(notification)
    }
    refreshChrome()
  }
}
