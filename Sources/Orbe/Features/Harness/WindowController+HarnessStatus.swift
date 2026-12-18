import AppKit
import SwiftUI

/// ハーネスタブの状態投影・ストリーム UI マウント・フォーカス同期・`u11` 入力挿入・`OrbeWindow` イベントフック配線。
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

    let actions = makeHarnessStreamActions(for: tab)
    let streamModel = MainActor.assumeIsolated {
      HarnessStreamModel(
        body: body, actions: actions, localization: localization,
        usageStore: harnessRuntime.usageStore)
    }
    body.onChange = { [weak streamModel] change in
      MainActor.assumeIsolated { streamModel?.handleBodyChange(change) }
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

  /// 前面ハーネスタブの入力欄へスキル等テキストを挿入可能か（`u11` 公開口）。
  var canInsertIntoActiveHarnessComposer: Bool {
    guard browserMode != .full, case .tab(let tab) = presentation,
      let streamModel = tab.harnessBody?.hostView.streamModel
    else { return false }
    return MainActor.assumeIsolated { streamModel.canAcceptComposerInsertion }
  }

  /// 前面ハーネスタブの入力欄へテキストを前置挿入し、右シートブラウザの焦点記憶を下層へ譲る（`u11` 公開口）。
  @discardableResult
  func insertIntoActiveHarnessComposer(_ text: String) -> Bool {
    guard browserMode != .full, case .tab(let tab) = presentation,
      let streamModel = tab.harnessBody?.hostView.streamModel
    else { return false }
    let canAccept = MainActor.assumeIsolated { streamModel.canAcceptComposerInsertion }
    guard canAccept else { return false }
    yieldBrowserToUnderlay(animated: false)
    MainActor.assumeIsolated { streamModel.insertIntoComposer(text) }
    if model.overlay == .none { focusSelection() }
    return true
  }

  /// `OrbeWindow.onFirstResponderChange` から実 `firstResponder` を前面ハーネスタブへ同期する。
  func syncActiveHarnessFocus(firstResponder: NSResponder?) {
    MainActor.assumeIsolated {
      let activeHarness = activeTab?.harnessBody?.hostView.streamModel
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

  private func makeHarnessStreamActions(for tab: WorkspaceTab) -> HarnessStreamActions {
    HarnessStreamActions(
      onRetryConnect: { [weak self, weak tab] in
        guard let self, let tab else { return }
        MainActor.assumeIsolated { self.retryHarnessConnect(for: tab) }
      },
      onOpenAdapterSettings: { [weak self, weak tab] kind in
        guard let self, let tab else { return }
        self.openHarnessAdapterSettings(focusing: kind, sourceTab: tab)
      },
      onOpenModelPalette: { [weak self, weak tab] in
        guard let self, let tab else { return }
        self.showHarnessModelPalette(for: tab)
      },
      onOpenApprovalPolicyPalette: { [weak self, weak tab] in
        guard let self, let tab else { return }
        self.showHarnessApprovalPolicyPalette(for: tab)
      },
      onOpenSessionsPalette: { [weak self, weak tab] in
        guard let self, let tab else { return }
        self.showHarnessSessionsPalette(for: tab)
      },
      onOpenUsagePopover: { [weak self, weak tab] in
        guard let self, let tab else { return }
        self.showHarnessUsagePopover(for: tab)
      },
      loadInputHistory: { [weak self] cwd in
        guard let self else { return [] }
        return MainActor.assumeIsolated {
          (try? self.harnessConversationStore.loadInputHistory(cwd: cwd, limit: nil).map(\.text))
            ?? []
        }
      },
      loadTrustedSkills: { [weak self, weak tab] cwd in
        guard let self else { return [] }
        let snapshot = self.harnessConfigStore.snapshot()
        let workspaceId = tab.flatMap { t in
          self.store.workspaceIndex(of: t).map { self.workspaces[$0].id }
        }
        return await Task.detached(priority: .userInitiated) {
          HarnessCatalogLoader.loadRuntime(
            repositoryPath: cwd,
            workspaceId: workspaceId,
            config: snapshot
          ).runtime.skills
        }.value
      },
      onStreamStateChanged: { [weak self, weak tab] in
        guard let self, let tab else { return }
        self.syncOpenHarnessPalettes(for: tab)
      }
    )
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

  /// アダプタ導入・更新・削除・カスタムコマンド変更・既定 CLI 変更後に、待機中の対象ハーネスタブへ自動再接続する。
  @MainActor
  @discardableResult
  func retryEligibleHarnessTabsAfterAdapterChange(
    _ trigger: HarnessAdapterAutoRetryTrigger
  ) -> Bool {
    guard !isTerminatingHarness else { return false }
    var seen: Set<ObjectIdentifier> = []
    let candidates = [pendingAdapterRetryTab, activeTab].compactMap { tab -> WorkspaceTab? in
      guard let tab else { return nil }
      let id = ObjectIdentifier(tab)
      guard seen.insert(id).inserted else { return nil }
      return tab
    }

    var retriedAny = false
    for tab in candidates {
      guard tab.activated, let body = tab.harnessBody, !body.isClosed, !body.isConnecting,
        let wsIndex = store.workspaceIndex(of: tab)
      else { continue }
      let workspace = workspaces[wsIndex]
      guard trigger.matchesWorkspace(workspace.id) else { continue }
      let settings = settingsStore.effective(override: workspace.settingsOverride)
      guard canAutoRetryHarnessTab(binding: body.binding, trigger: trigger, settings: settings)
      else { continue }
      retryHarnessConnect(for: tab)
      if tab === pendingAdapterRetryTab {
        pendingAdapterRetryTab = nil
      }
      retriedAny = true
    }
    return retriedAny
  }

  private func canAutoRetryHarnessTab(
    binding: HarnessTabBinding,
    trigger: HarnessAdapterAutoRetryTrigger,
    settings: EffectiveSettings
  ) -> Bool {
    switch binding {
    case .fresh(failure: .adapterNotInstalled), .fresh(failure: .adapterSetupRequired):
      guard
        case .success(let resolvedKind) = harnessAdapterResolver.resolveDefaultKind(
          settings: settings),
        (try? harnessAdapterResolver.resolveCommand(for: resolvedKind, settings: settings)) != nil
      else { return false }
      switch trigger {
      case .adapterAvailable(let changed), .adapterCommandChanged(let changed, _, _):
        return changed == resolvedKind
      case .defaultAgentChanged:
        return true
      }
    case .saved(_, failure: .adapterNotInstalled(let missingKind)):
      guard let requiredKind = missingKind else { return false }
      return canAutoRetrySavedKind(requiredKind, trigger: trigger, settings: settings)
    case .saved(let saved, failure: .adapterSetupRequired(let failedKind, _)):
      guard let requiredKind = failedKind ?? saved.sessions.first(where: { $0.id == "s1" })?.kind
      else { return false }
      return canAutoRetrySavedKind(requiredKind, trigger: trigger, settings: settings)
    default:
      return false
    }
  }

  private func canAutoRetrySavedKind(
    _ requiredKind: HarnessAgentKind,
    trigger: HarnessAdapterAutoRetryTrigger,
    settings: EffectiveSettings
  ) -> Bool {
    switch trigger {
    case .adapterAvailable(let changed) where changed == requiredKind,
      .adapterCommandChanged(let changed, _, _) where changed == requiredKind:
      return (try? harnessAdapterResolver.resolveCommand(for: requiredKind, settings: settings))
        != nil
    default:
      return false
    }
  }
}

/// ハーネスタブ自動再接続の評価トリガ。
enum HarnessAdapterAutoRetryTrigger: Equatable {
  case adapterAvailable(HarnessAgentKind)
  case adapterCommandChanged(kind: HarnessAgentKind, scope: SettingsScope, workspaceId: UUID)
  case defaultAgentChanged(scope: SettingsScope, workspaceId: UUID)

  static func from(
    settingID: SettingID, scope: SettingsScope, workspaceId: UUID
  ) -> HarnessAdapterAutoRetryTrigger? {
    switch settingID {
    case .harnessAdapterCommandClaude:
      .adapterCommandChanged(kind: .claude, scope: scope, workspaceId: workspaceId)
    case .harnessAdapterCommandCodex:
      .adapterCommandChanged(kind: .codex, scope: scope, workspaceId: workspaceId)
    case .harnessAdapterCommandAgy:
      .adapterCommandChanged(kind: .agy, scope: scope, workspaceId: workspaceId)
    case .harnessDefaultAgent:
      .defaultAgentChanged(scope: scope, workspaceId: workspaceId)
    default:
      nil
    }
  }

  func matchesWorkspace(_ workspaceId: UUID) -> Bool {
    switch self {
    case .adapterAvailable:
      true
    case .adapterCommandChanged(_, let scope, let targetId),
      .defaultAgentChanged(let scope, let targetId):
      scope == .global || workspaceId == targetId
    }
  }
}
