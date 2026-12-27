import AppKit
import SwiftUI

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

    let streamModel = MainActor.assumeIsolated { makeHarnessStreamModel(for: tab, body: body) }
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

  @MainActor
  private func makeHarnessStreamModel(
    for tab: WorkspaceTab, body: HarnessTabBody
  ) -> HarnessStreamModel {
    let model = HarnessStreamModel(
      body: body, actions: makeHarnessStreamActions(for: tab), localization: localization,
      usageStore: harnessRuntime.usageStore)
    model.fallbackPolicy = makeHarnessFallbackPolicyReader()
    model.efforts = HarnessDefaultEffortSource(runtime: harnessRuntime) { [weak model] in
      model?.resolvedCwdPath() ?? ""
    }
    model.focusCoordinator.allowsActiveFocus = { [weak self, weak tab] in
      guard let self, let tab else { return false }
      return self.exposedHarnessTab === tab
    }
    return model
  }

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

  private var exposedHarnessTab: WorkspaceTab? {
    guard window.isKeyWindow, model.overlay == .none,
      case .tab(let tab) = presentation,
      tab.harnessBody != nil
    else { return nil }
    return tab
  }

  func syncExposedHarnessConfirmGuard() {
    let current = exposedHarnessTab
    let previous = lastExposedHarnessTab
    lastExposedHarnessTab = current
    guard let current, current !== previous,
      let stream = current.harnessBody?.hostView.streamModel
    else { return }
    MainActor.assumeIsolated {
      stream.armDockConfirmGuard()
    }
  }

  func wireHarnessWindowEvents() {
    window.onFirstResponderChange = { [weak self] responder in
      self?.syncActiveHarnessFocus(firstResponder: responder)
    }
    window.onKeyDown = { [weak self] event in
      guard let self else { return false }
      if self.handleOverlayKey(event) || self.handleHarnessStashPopoverKeyDown(event) {
        return true
      }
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

  @MainActor
  func makeHarnessFallbackPolicyReader() -> HarnessFallbackPolicyReader {
    let configStore = harnessConfigStore
    return HarnessFallbackPolicyReader(
      signals: harnessRuntime.policySignals,
      readConditions: { [weak self] in
        guard let self else { return .defaults }
        let settings = EffectiveSettings(self.settingsStore.global)
        return HarnessFallbackConditions(
          threshold: settings.harnessFallbackThreshold,
          overagePolicy: settings.harnessFallbackOverage)
      },
      reservedPools: { [weak configStore] in configStore?.reservedPools ?? [] },
      canEditReserve: { [weak configStore] in configStore?.isAvailable ?? false },
      setReserved: { [weak configStore] reserved, pool in
        try? configStore?.setPoolReserved(reserved, kind: pool.kind, poolId: pool.poolId)
      },
      openSettings: { [weak self] in self?.openHarnessFallbackSettings() })
  }
}
