import AppKit
import SwiftUI

/// ハーネスタブの状態投影・ストリーム UI マウント・フォーカス同期・`OrbeWindow` イベントフック配線。
extension WindowController {
  func wireHarnessBody(_ body: HarnessTabBody, for tab: WorkspaceTab) {
    body.hostView.isHostOverlayPresented = { [weak self] in
      guard let self else { return false }
      return self.model.overlay != .none
    }
    body.onCwdSync = { [weak self, weak tab] in self?.syncHarnessCwd(tab) }
    body.onProjectionChange = { [weak self, weak tab] change in
      guard let self, let tab else { return }
      self.handleHarnessProjectionChange(change, for: tab)
    }
    let conversationId = body.conversationId.uuidString
    MainActor.assumeIsolated {
      body.stash.onChange = { [weak conversationStore = harnessConversationStore] items in
        conversationStore?.saveStash(items, conversationId: conversationId)
      }
    }

    let actions = makeHarnessStreamActions(for: tab)
    let streamModel = MainActor.assumeIsolated {
      let model = HarnessStreamModel(
        body: body, actions: actions, localization: localization,
        usageStore: harnessRuntime.usageStore)
      model.fallbackPolicy = makeHarnessFallbackPolicyReader(for: tab)
      model.focusCoordinator.allowsActiveFocus = { [weak self, weak tab] in
        guard let self, let tab else { return false }
        return self.exposedHarnessTab === tab
      }
      return model
    }
    body.onChange = { [weak self, weak streamModel] change in
      MainActor.assumeIsolated {
        streamModel?.handleBodyChange(change)
        if case .bodyChanged = change { self?.rescheduleFallbackRecoveryCheck() }
      }
    }
    body.onFocusInquiry = { [weak streamModel] sessionId in
      MainActor.assumeIsolated { streamModel?.handleFocusInquiry(sessionId: sessionId) }
    }
    body.hostView.focusTarget = { [weak streamModel] in
      MainActor.assumeIsolated { streamModel?.resolveFocusTarget() }
    }
    body.hostView.onHarnessKeyEquivalent = { [weak streamModel] event in
      MainActor.assumeIsolated { streamModel?.handleKeyEquivalent(event) ?? false }
    }
    body.hostView.onHarnessFaceAction = { [weak streamModel] action in
      MainActor.assumeIsolated { streamModel?.handleFaceAction(action) ?? false }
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
        .environment(\.harnessLinkHover, body.hostView.linkHoverController)
        .environment(\.harnessTextZoom, harnessTextZoom)
    )
    body.hostView.setContent(hostingView)
  }

  /// `OrbeWindow.onFirstResponderChange`・オーバーレイ開閉・ウィンドウ key 切替から実 `firstResponder` を前面ハーネスタブへ同期する。
  /// 非露出時（オーバーレイ表示中・ウィンドウ非 key・非タブ面）はハーネスタブがキー裁定を所有しないため全タブを `.none` へ落とし、復帰時の進入を検知させる。
  func syncActiveHarnessFocus(firstResponder: NSResponder?) {
    MainActor.assumeIsolated {
      let activeHarness = exposedHarnessTab?.harnessBody?.hostView.streamModel
      for ref in store.allTabs() {
        guard let stream = ref.tab.harnessBody?.hostView.streamModel else { continue }
        if stream === activeHarness {
          stream.syncFirstResponder(firstResponder)
        } else if stream.focusCoordinator.activeFocus != .none {
          stream.syncFirstResponder(nil)
        }
      }
    }
  }

  /// 現在ウィンドウ最前面で操作可能に露出しているハーネスタブ。
  private var exposedHarnessTab: WorkspaceTab? {
    guard window.isKeyWindow, model.overlay == .none,
      case .tab(let tab) = presentation,
      tab.harnessBody != nil
    else { return nil }
    return tab
  }

  /// 露出ハーネスタブの非露出→露出（別タブ切替を含む）遷移を単一追跡し、確認待ちがあれば 350ms 誤操作ガードを起動する。
  /// 露出状態のまま継続している場合は再起動しない。
  func syncExposedHarnessConfirmGuard() {
    let current = exposedHarnessTab
    let previous = lastExposedHarnessTab
    lastExposedHarnessTab = current
    guard let current, current !== previous,
      let stream = current.harnessBody?.hostView.streamModel
    else { return }
    MainActor.assumeIsolated {
      if stream.hasActiveInquiry {
        stream.inquiryDock.armConfirmGuard()
      }
    }
  }

  /// `OrbeWindow` の焦点変更通知・非変換時 `.keyDown`・`.leftMouseDown` 押下前後フックを配線する。
  func wireHarnessWindowEvents() {
    window.onFirstResponderChange = { [weak self] responder in
      self?.syncActiveHarnessFocus(firstResponder: responder)
    }
    window.onKeyDown = { [weak self] event in
      guard let self else { return false }
      if self.handleHarnessStashPopoverKeyDown(event) { return true }
      guard self.activeHarnessOwnsKeyRouting else { return false }
      return self.activeTab?.harnessBody?.hostView.handleLocalKeyDown(event) ?? false
    }
    window.onWillLeftMouseDown = { [weak self] event in
      guard let self,
        self.model.overlay == .none,
        case .tab(let tab) = self.presentation,
        let host = tab.harnessBody?.hostView,
        !host.isHiddenOrHasHiddenAncestor,
        let hit = self.window.contentView?.hitTest(event.locationInWindow),
        hit === host || hit.isDescendant(of: host)
      else { return nil }
      return { [weak self, weak tab, weak host] in
        guard let self, let tab, let host,
          self.model.overlay == .none,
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
    guard !isTerminatingHarness else { return }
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

  /// タブが属する workspace の実効の切替条件と、設定 DB の温存を読む口。
  @MainActor
  func makeHarnessFallbackPolicyReader(for tab: WorkspaceTab) -> HarnessFallbackPolicyReader {
    let configStore = harnessConfigStore
    return HarnessFallbackPolicyReader(
      signals: harnessRuntime.policySignals,
      readConditions: { [weak self, weak tab] in
        guard let self, let tab else { return .defaults }
        let settings = self.harnessTabSettings(for: tab)
        return HarnessFallbackConditions(
          threshold: settings.harnessFallbackThreshold,
          overagePolicy: settings.harnessFallbackOverage)
      },
      reservedPools: { [weak configStore] in configStore?.reservedPools ?? [] },
      canEditReserve: { [weak configStore] in configStore?.isAvailable ?? false },
      setReserved: { [weak configStore] reserved, pool in
        try? configStore?.setPoolReserved(reserved, kind: pool.kind, poolId: pool.poolId)
      },
      openSettings: { [weak self, weak tab] in
        guard let self, let tab else { return }
        self.openHarnessFallbackSettings(for: tab)
      })
  }
}
