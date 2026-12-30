import AppKit
import SwiftUI

extension WindowController {
  func makeHarnessFace(of tab: WorkspaceTab) {
    guard let body = tab.harnessBody else { return }
    wireHarnessBody(body, for: tab)
    guard body.storageScope == .home else { return }
    MainActor.assumeIsolated {
      harnessHost(of: tab)?.streamModel?.home = HomeScreenModel(tips: homeTips)
    }
  }

  private func wireHarnessBody(_ body: HarnessTabBody, for tab: WorkspaceTab) {
    let host = HarnessTabHostView(translucency: chromeTranslucency)
    tabFaces[ObjectIdentifier(tab)] = (tab, .harness(host))
    host.onWindowCommand = { [weak self] command in self?.handleWindowCommand(command) }
    host.isHostOverlayPresented = { [weak self] in
      guard let self else { return false }
      return self.model.overlay != .none
    }
    let actions = makeHarnessStreamActions(for: tab)
    let streamModel = MainActor.assumeIsolated {
      let model = HarnessStreamModel(
        body: body, actions: actions, localization: localization,
        usageStore: harnessRuntime.usageStore)
      wireHarnessDraftPersistence(body, composer: model.composer)
      model.fallbackPolicy = makeHarnessFallbackPolicyReader(for: tab)
      model.efforts = HarnessDefaultEffortSource(runtime: harnessRuntime) { [weak model] in
        model?.resolvedCwdPath() ?? ""
      }
      model.focusCoordinator.allowsActiveFocus = { [weak self, weak tab] in
        guard let self, let tab else { return false }
        return self.exposedHarnessTab === tab
      }
      return model
    }
    connect(body, to: streamModel)
    host.focusTarget = { [weak streamModel] in
      MainActor.assumeIsolated { streamModel?.resolveFocusTarget() }
    }
    host.onHarnessKeyEquivalent = { [weak streamModel] event in
      MainActor.assumeIsolated { streamModel?.handleKeyEquivalent(event) ?? false }
    }
    host.onHarnessFaceAction = { [weak streamModel] action in
      MainActor.assumeIsolated { streamModel?.handleFaceAction(action) ?? false }
    }
    host.onHarnessKeyDown = { [weak streamModel] event in
      MainActor.assumeIsolated { streamModel?.handleLocalKeyDown(event) ?? false }
    }
    host.streamModel = streamModel

    let hostingView = NSHostingView(
      rootView: HarnessTabScreenView(model: streamModel)
        .environment(\.chromeTranslucency, chromeTranslucency)
        .environment(\.localization, localization)
        .environment(\.chromeFontResolver, fontResolver)
        .environment(\.harnessLinkHover, host.linkHoverController)
        .environment(\.harnessTextZoom, harnessTextZoom)
    )
    host.setContent(hostingView)
  }

  private func connect(_ body: HarnessTabBody, to streamModel: HarnessStreamModel) {
    body.onChange = { [weak self, weak streamModel] change in
      MainActor.assumeIsolated {
        streamModel?.handleBodyChange(change)
        if case .bodyChanged = change { self?.rescheduleFallbackRecoveryCheck() }
      }
    }
    body.isBeingEdited = { [weak self, weak streamModel] input in
      MainActor.assumeIsolated {
        guard let streamModel else { return false }
        let popover = self?.model.harnessStashPopover
        return streamModel.isEditing(
          input, editedStashSeq: popover?.stream === streamModel ? popover?.editedSeq : nil)
      }
    }
    body.onFocusInquiry = { [weak streamModel] sessionId in
      MainActor.assumeIsolated { streamModel?.handleFocusInquiry(sessionId: sessionId) }
    }
  }

  @MainActor
  private func wireHarnessDraftPersistence(_ body: HarnessTabBody, composer: HarnessComposerModel) {
    let conversationStore = harnessConversationStore
    body.stash.onChange = { [weak body, weak conversationStore] items in
      guard let body, !body.pendingDraftRestoration.contains(.stash) else { return }
      conversationStore?.saveStash(items, scope: body.storageScope)
    }
    body.stash.moveFromComposer = { [weak body, weak conversationStore] items in
      guard let body, let conversationStore, conversationStore.isAvailable else { return true }
      guard !body.pendingDraftRestoration.contains(.stash) else { return false }
      return conversationStore.moveComposerDraftToStash(
        items, scope: body.storageScope,
        clearDraft: !body.pendingDraftRestoration.contains(.composer))
    }
    composer.onPersistableDraftChange = { [weak body, weak conversationStore] text in
      guard let body, !body.pendingDraftRestoration.contains(.composer) else { return }
      conversationStore?.scheduleComposerDraftSave(text, scope: body.storageScope)
    }
  }

  func syncActiveHarnessFocus(firstResponder: NSResponder?) {
    MainActor.assumeIsolated {
      let activeHarness = exposedHarnessTab.flatMap(harnessHost(of:))?.streamModel
      for ref in store.allTabs() {
        guard let stream = harnessHost(of: ref.tab)?.streamModel else { continue }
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
      let stream = harnessHost(of: current)?.streamModel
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
      if self.handleUpdateChangesKeyDown(event) || self.handleOverlayKey(event)
        || self.handleHarnessStashPopoverKeyDown(event)
      {
        return true
      }
      guard self.activeHarnessOwnsKeyRouting else { return false }
      return self.activeTab.flatMap(self.harnessHost(of:))?.handleLocalKeyDown(event) ?? false
    }
    window.onWillLeftMouseDown = { [weak self] event in
      guard let self,
        self.model.overlay == .none,
        case .tab(let tab) = self.presentation,
        let host = self.harnessHost(of: tab),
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

  @MainActor
  func harnessQuotaModelHints(for tab: WorkspaceTab?) -> HarnessQuotaModelHints {
    guard case .live(let hub) = tab?.harnessBody?.binding else {
      return harnessHubRegistry.quotaModelHints()
    }
    return harnessHubRegistry.quotaModelHints(preferredHub: hub)
  }

  @MainActor
  func makeHarnessFallbackPolicyReader(for tab: WorkspaceTab? = nil) -> HarnessFallbackPolicyReader
  {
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
      modelHints: { [weak self, weak tab] in
        self?.harnessQuotaModelHints(for: tab) ?? .empty
      },
      canEditReserve: { [weak configStore] in configStore?.isAvailable ?? false },
      setReserved: { [weak configStore] reserved, pool in
        try? configStore?.setPoolReserved(reserved, kind: pool.kind, poolId: pool.poolId)
      },
      openSettings: { [weak self] in self?.openHarnessFallbackSettings() })
  }
}
