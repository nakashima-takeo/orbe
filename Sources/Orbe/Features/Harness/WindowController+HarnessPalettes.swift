import AppKit

/// ハーネスタブ向け補助パレット（`model` / 承認ポリシー / `sessions`）の提示・ライブ追従・離脱時自動閉鎖。
extension WindowController {
  func showHarnessModelPalette(for tab: WorkspaceTab) {
    guard !model.overlay.isModal else { return }
    guard case .tab(let active) = presentation, active === tab else { return }
    guard let stream = tab.harnessBody?.hostView.streamModel else { return }
    let palette: HarnessModelPaletteModel? = MainActor.assumeIsolated {
      guard let hub = stream.liveHub else { return nil }
      let snapshot = makeHarnessModelPaletteSnapshot(hub: hub)
      let p = HarnessModelPaletteModel(
        workspaceId: current.id,
        tabId: tab.id,
        snapshot: snapshot,
        localization: localization
      )
      p.onSubmitModel = { [weak hub] target in
        guard let hub else { return .rejected("会話は終了しています。") }
        return await hub.setModel(target)
      }
      p.onDismiss = { [weak self] in self?.dismissPalette() }
      return p
    }
    guard let palette else { return }
    model.harnessModelPalette = palette
    model.overlay = .harnessModelPalette
    MainActor.assumeIsolated { palette.focus() }
    reconfirmFocusNextTick()
  }

  func showHarnessApprovalPolicyPalette(for tab: WorkspaceTab) {
    guard !model.overlay.isModal else { return }
    guard case .tab(let active) = presentation, active === tab else { return }
    guard let stream = tab.harnessBody?.hostView.streamModel else { return }
    let palette: HarnessApprovalPolicyPaletteModel? = MainActor.assumeIsolated {
      guard let hub = stream.liveHub else { return nil }
      let snapshot = makeHarnessApprovalPolicyPaletteSnapshot(hub: hub)
      let p = HarnessApprovalPolicyPaletteModel(
        workspaceId: current.id,
        tabId: tab.id,
        snapshot: snapshot,
        localization: localization
      )
      p.onSubmitPolicy = { [weak hub] target in
        guard let hub else { return .rejected("会話は終了しています。") }
        return await hub.setApprovalPolicy(target)
      }
      p.onDismiss = { [weak self] in self?.dismissPalette() }
      return p
    }
    guard let palette else { return }
    model.harnessApprovalPolicyPalette = palette
    model.overlay = .harnessApprovalPolicyPalette
    MainActor.assumeIsolated { palette.focus() }
    reconfirmFocusNextTick()
  }

  func showHarnessSessionsPalette(for tab: WorkspaceTab) {
    guard !model.overlay.isModal else { return }
    guard case .tab(let active) = presentation, active === tab else { return }
    guard let stream = tab.harnessBody?.hostView.streamModel else { return }
    let palette: HarnessSessionsPaletteModel = MainActor.assumeIsolated {
      let snapshot = HarnessSessionsPaletteModel.Snapshot(
        sessions: stream.sessions,
        inquiries: stream.inquiries,
        activeSessionId: stream.activeDisplayedSessionId
      )
      let p = HarnessSessionsPaletteModel(
        workspaceId: current.id,
        tabId: tab.id,
        snapshot: snapshot,
        localization: localization
      )
      p.onSelectSession = { [weak tab] target in
        MainActor.assumeIsolated {
          tab?.harnessBody?.hostView.streamModel?.inspectSession(target)
        }
      }
      p.onDismiss = { [weak self] in self?.dismissPalette() }
      return p
    }
    model.harnessSessionsPalette = palette
    model.overlay = .harnessSessionsPalette
    MainActor.assumeIsolated { palette.focus() }
    reconfirmFocusNextTick()
  }

  /// 開いているハーネス補助パレットが紐付いた workspace・タブ・面（`.tab`）から離れたら自動で閉じる。
  func dismissHarnessPalettesIfDetached() {
    let binding: (workspaceId: UUID, tabId: Int)?
    switch model.overlay {
    case .harnessModelPalette:
      binding = model.harnessModelPalette.map { ($0.workspaceId, $0.tabId) }
    case .harnessApprovalPolicyPalette:
      binding = model.harnessApprovalPolicyPalette.map { ($0.workspaceId, $0.tabId) }
    case .harnessSessionsPalette:
      binding = model.harnessSessionsPalette.map { ($0.workspaceId, $0.tabId) }
    default:
      return
    }
    guard let binding else { return }
    if case .tab(let active) = presentation,
      active.id == binding.tabId, current.id == binding.workspaceId
    {
      return
    }
    dismissPalette()
  }

  /// ストリーム状態・セッション・問い合わせ変化に合わせて開いているハーネス補助パレットを同期更新する。
  func syncOpenHarnessPalettes(for tab: WorkspaceTab) {
    switch model.overlay {
    case .harnessModelPalette:
      guard let palette = model.harnessModelPalette, palette.tabId == tab.id else { return }
      let snapshot: HarnessModelPaletteModel.Snapshot? = MainActor.assumeIsolated {
        guard let hub = tab.harnessBody?.hostView.streamModel?.liveHub else { return nil }
        return makeHarnessModelPaletteSnapshot(hub: hub)
      }
      guard let snapshot else {
        dismissPalette()
        return
      }
      MainActor.assumeIsolated { palette.update(snapshot: snapshot) }
    case .harnessApprovalPolicyPalette:
      guard let palette = model.harnessApprovalPolicyPalette, palette.tabId == tab.id else {
        return
      }
      let snapshot: HarnessApprovalPolicyPaletteModel.Snapshot? = MainActor.assumeIsolated {
        guard let hub = tab.harnessBody?.hostView.streamModel?.liveHub else { return nil }
        return makeHarnessApprovalPolicyPaletteSnapshot(hub: hub)
      }
      guard let snapshot else {
        dismissPalette()
        return
      }
      MainActor.assumeIsolated { palette.update(snapshot: snapshot) }
    case .harnessSessionsPalette:
      guard let palette = model.harnessSessionsPalette, palette.tabId == tab.id,
        let stream = tab.harnessBody?.hostView.streamModel
      else { return }
      MainActor.assumeIsolated {
        palette.update(
          snapshot: HarnessSessionsPaletteModel.Snapshot(
            sessions: stream.sessions,
            inquiries: stream.inquiries,
            activeSessionId: stream.activeDisplayedSessionId
          )
        )
      }
    default:
      break
    }
  }

  @MainActor
  private func makeHarnessModelPaletteSnapshot(
    hub: HarnessHub
  ) -> HarnessModelPaletteModel.Snapshot {
    let root = hub.sessionSnapshot(id: "s1")
    let kind = root?.kind ?? hub.rootSession.kind
    let choice = hub.modelChoice(forSession: "s1")
    return HarnessModelPaletteModel.Snapshot(
      kind: kind,
      currentModel: root?.model ?? choice?.currentValue,
      choice: choice,
      blocker: hub.modelSwitchBlocker
    )
  }

  @MainActor
  private func makeHarnessApprovalPolicyPaletteSnapshot(
    hub: HarnessHub
  ) -> HarnessApprovalPolicyPaletteModel.Snapshot {
    let root = hub.sessionSnapshot(id: "s1")
    let kind = root?.kind ?? hub.rootSession.kind
    return HarnessApprovalPolicyPaletteModel.Snapshot(
      kind: kind,
      currentPolicy: hub.approvalPolicy,
      blocker: hub.approvalPolicySwitchBlocker,
      hasRunningNextTurnApprovalSession: hub.hasRunningNextTurnApprovalSession
    )
  }
}
