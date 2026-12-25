import Foundation

/// ハーネス設定・アダプタ変更後の単一調停口。0 ターン目ドラフトの環境と未解決・未明示項目を最新へそろえ、
/// アダプタ起因で止まったタブは条件がそろえば 1 回の操作で自動再接続する。
extension WindowController {
  /// 戻り値は自動再接続を実際に始めた CLI。
  @MainActor
  @discardableResult
  func reconcileHarnessTabsAfterChange(
    _ trigger: HarnessSettingsOrAdapterChangeTrigger
  ) -> Set<HarnessAgentKind> {
    guard !isTerminatingHarness else { return [] }
    var retriedKinds: Set<HarnessAgentKind> = []
    if case .fallbackSettingsChanged = trigger {
      harnessRuntime.notifyFallbackSettingsChanged()
    } else if trigger.reinspectAdapters {
      let inspections = inspectHarnessWorkspaces(for: trigger)
      var handledTabIds: Set<ObjectIdentifier> = []
      retriedKinds = autoRetryHarnessCandidates(
        trigger, inspections: inspections, handledTabIds: &handledTabIds)
      refreshFreshHarnessTabs(inspections: inspections, excluding: handledTabIds)
    } else {
      refreshDraftSettingsWithoutInspection(trigger)
    }
    if let activeTab { syncOpenHarnessPalettes(for: activeTab) }
    return retriedKinds
  }

  /// 承認ポリシーだけの変更。アダプタ診断は保ったまま（ファイル I/O なし）ドラフトへ反映する。
  @MainActor
  private func refreshDraftSettingsWithoutInspection(
    _ trigger: HarnessSettingsOrAdapterChangeTrigger
  ) {
    for workspace in workspaces where trigger.matchesWorkspace(workspace.id) {
      let approvalPolicy = settingsStore.effective(override: workspace.settingsOverride)[
        SettingKeys.harnessApprovalPolicy]
      for tab in store.allTabs(in: workspace) {
        guard let body = tab.harnessBody, !body.isClosed, let current = body.draftEnvironment
        else { continue }
        body.updateDraftEnvironment(current) { draft, failure in
          draft.applyImplicitApprovalPolicy(approvalPolicy)
          return failure
        }
      }
    }
  }

  /// フォールバックの判定材料（優先順・温存・使用量・切替条件・アダプタ構成）の変更後、全候補不可で止まった
  /// 0 ターン目ドラフトの起動時解決をやり直し、起動できるようになったものは失敗を解除する。
  @MainActor
  func refreshFallbackUnavailableHarnessTabs() {
    guard !isTerminatingHarness else { return }
    let path = harnessAdapterResolver.pathProvider()
    var didChange = false
    for workspace in workspaces {
      let bodies = store.allTabs(in: workspace).compactMap { tab -> HarnessTabBody? in
        guard let body = tab.harnessBody, !body.isClosed, !body.isConnecting,
          case .allFallbackCandidatesUnavailable = body.connectFailure
        else { return nil }
        return body
      }
      guard !bodies.isEmpty else { continue }
      let inspection = inspectHarnessWorkspace(workspace, path: path)
      for body in bodies {
        let before = body.connectFailure
        body.updateDraftEnvironment(inspection.environment) { draft, failure in
          inspection.refreshFreshDraft(&draft, failure: failure, availabilityChanged: false)
        }
        didChange = didChange || body.connectFailure != before
      }
    }
    if didChange, let activeTab { syncOpenHarnessPalettes(for: activeTab) }
    rescheduleFallbackRecoveryCheck()
  }

  /// 全候補不可で止まったドラフトの最短回復時刻へ再評価を 1 回だけ予約し直す（該当が無ければ予約を取り消す）。
  /// 結合状態の変化・タブの閉鎖・再評価のたびに呼ぶ。
  @MainActor
  func rescheduleFallbackRecoveryCheck() {
    let scheduler = harnessRuntime.fallbackRecoveryScheduler
    guard !isTerminatingHarness else {
      scheduler.cancel()
      return
    }
    let earliest = store.allTabs().compactMap { ref -> Date? in
      guard let body = ref.tab.harnessBody, !body.isClosed, !body.isConnecting,
        case .allFallbackCandidatesUnavailable(let recoveryAt?, _)? = body.connectFailure
      else { return nil }
      return recoveryAt
    }.min()
    scheduler.schedule(at: earliest, now: harnessRuntime.usageStore.now()) { [weak self] in
      self?.refreshFallbackUnavailableHarnessTabs()
    }
  }

  /// 対象 workspace ごとの最新診断（`.fresh` タブを持つ workspace だけを 1 回の `ShellPATH` で調べる）。
  @MainActor
  private func inspectHarnessWorkspaces(
    for trigger: HarnessSettingsOrAdapterChangeTrigger
  ) -> [ObjectIdentifier: HarnessWorkspaceInspection] {
    let targets = workspaces.filter { workspace in
      trigger.matchesWorkspace(workspace.id)
        && store.allTabs(in: workspace).contains { $0.harnessBody?.draftConfig != nil }
    }
    guard !targets.isEmpty else { return [:] }
    let path = harnessAdapterResolver.pathProvider()
    var result: [ObjectIdentifier: HarnessWorkspaceInspection] = [:]
    for workspace in targets {
      result[ObjectIdentifier(workspace)] = inspectHarnessWorkspace(workspace, path: path)
    }
    return result
  }

  /// 自動再接続の候補（アダプタ設定へ遷移した元のタブと前面タブ）を裁定する。戻り値は再接続を始めた CLI。
  @MainActor
  private func autoRetryHarnessCandidates(
    _ trigger: HarnessSettingsOrAdapterChangeTrigger,
    inspections: [ObjectIdentifier: HarnessWorkspaceInspection],
    handledTabIds: inout Set<ObjectIdentifier>
  ) -> Set<HarnessAgentKind> {
    var seen: Set<ObjectIdentifier> = []
    let candidates = [pendingAdapterRetryTab, activeTab].compactMap { tab -> WorkspaceTab? in
      guard let tab, seen.insert(ObjectIdentifier(tab)).inserted else { return nil }
      return tab
    }
    var retriedKinds: Set<HarnessAgentKind> = []
    for tab in candidates {
      guard tab.activated, let body = tab.harnessBody, !body.isClosed, !body.isConnecting,
        let wsIndex = store.workspaceIndex(of: tab)
      else { continue }
      let workspace = workspaces[wsIndex]
      guard trigger.matchesWorkspace(workspace.id) else { continue }
      let outcome: AutoRetryOutcome
      switch body.binding {
      case .saved(let saved, let failure?):
        guard
          let requiredKind = Self.requiredAdapterKind(of: saved, failure: failure),
          trigger.changedAdapterKinds.contains(requiredKind),
          harnessRuntime.inspectAdapters(settings: harnessTabSettings(for: tab))[requiredKind]?
            .isAvailable == true
        else { continue }
        retryHarnessConnect(for: tab)
        outcome = body.isConnecting ? .started(requiredKind) : .notStarted
      case .fresh(let draft, _, let failure?) where Self.isAdapterRetryableFailure(failure):
        guard let inspection = inspections[ObjectIdentifier(workspace)],
          Self.canAutoRetryFreshTab(
            draft: draft, failure: failure, trigger: trigger, inspection: inspection)
        else { continue }
        handledTabIds.insert(ObjectIdentifier(tab))
        outcome = autoRetryFreshTab(
          tab, body: body, draft: draft, workspace: workspace, inspection: inspection)
      default:
        continue
      }
      if outcome != .notStarted, tab === pendingAdapterRetryTab { pendingAdapterRetryTab = nil }
      if case .started(let kind) = outcome { retriedKinds.insert(kind) }
    }
    return retriedKinds
  }

  private enum AutoRetryOutcome: Equatable {
    case started(HarnessAgentKind)
    /// 送信せず失敗を解除してドラフトへ戻した（0 ターン目ドラフトのみ）。
    case returnedToDraft
    /// 接続を開始できなかった（失敗と入力欄の内容は保つ）。
    case notStarted
  }

  /// 失敗した初回入力が原文のまま出どころ（入力欄・Stash）に残っていれば、その原文で接続をやり直す。書き換え中・
  /// 変換中・編集中・空・`/model` なら送信せず、失敗を解除してドラフトへ戻すだけにする（書きかけを奪わない）。
  @MainActor
  private func autoRetryFreshTab(
    _ tab: WorkspaceTab,
    body: HarnessTabBody,
    draft: HarnessDraftConfig,
    workspace: Workspace,
    inspection: HarnessWorkspaceInspection
  ) -> AutoRetryOutcome {
    guard let stream = body.hostView.streamModel,
      let input = stream.autoRetryFreshInput(
        editingStashSeq: model.harnessStashPopover?.stream === stream
          ? model.harnessStashPopover?.editedSeq : nil)
    else {
      body.updateDraftEnvironment(inspection.environment) { draft, _ in
        draft.fillUnresolvedKind(from: inspection.makeInitialDraft())
        draft.applyImplicitApprovalPolicy(inspection.approvalPolicy)
        return nil
      }
      return .returnedToDraft
    }
    startFreshHarnessConnect(
      body: body, tab: tab, workspace: workspace, overrideDraft: draft,
      pendingFirstInput: input, preinspected: inspection)
    guard let target = body.connectingTarget else { return .notStarted }
    stream.clearComposerAfterFreshStart(of: input)
    return .started(target.kind)
  }

  /// 自動再接続の対象にならなかった `.fresh` タブへ最新環境を反映し、失敗バナーを整合させる。
  @MainActor
  private func refreshFreshHarnessTabs(
    inspections: [ObjectIdentifier: HarnessWorkspaceInspection],
    excluding handledTabIds: Set<ObjectIdentifier>
  ) {
    for workspace in workspaces {
      guard let inspection = inspections[ObjectIdentifier(workspace)] else { continue }
      for tab in store.allTabs(in: workspace)
      where !handledTabIds.contains(ObjectIdentifier(tab)) {
        guard let body = tab.harnessBody, !body.isClosed else { continue }
        body.updateDraftEnvironment(inspection.environment) { draft, failure in
          inspection.refreshFreshDraft(&draft, failure: failure, availabilityChanged: true)
        }
      }
    }
  }

  /// アダプタの導入・コマンド変更で解消し得る初回接続の失敗（単一 CLI のアダプタ失敗と、全候補がアダプタ起因の全候補不可）。
  private static func isAdapterRetryableFailure(_ failure: HarnessConnectFailure) -> Bool {
    switch failure {
    case .adapterNotInstalled, .adapterSetupRequired: true
    case .allFallbackCandidatesUnavailable(_, let hasAdapterProblemOnly): hasAdapterProblemOnly
    case .other: false
    }
  }

  /// アダプタの導入・コマンド変更で原因が解消したか。単一 CLI の失敗は、失敗した CLI（CLI なしで送信したときの失敗は、
  /// 変わった CLI のどれか）が使えるようになったとき、全候補不可は起動時解決で起動できるようになったときに
  /// 解消とみなす。
  private static func canAutoRetryFreshTab(
    draft: HarnessDraftConfig,
    failure: HarnessConnectFailure,
    trigger: HarnessSettingsOrAdapterChangeTrigger,
    inspection: HarnessWorkspaceInspection
  ) -> Bool {
    if case .allFallbackCandidatesUnavailable = failure {
      if case .launch = inspection.resolveRootLaunch(for: draft) { return true }
      return false
    }
    let target = draft.kind.map { failure.focusKind ?? $0 }
    return trigger.changedAdapterKinds.contains { kind in
      (target == nil || kind == target)
        && inspection.environment.adapterStatuses[kind]?.isAvailable == true
    }
  }

  /// アダプタ起因で再開に失敗した会話が必要とする CLI。
  static func requiredAdapterKind(
    of saved: HarnessSavedConversation, failure: HarnessConnectFailure
  ) -> HarnessAgentKind? {
    switch failure {
    case .adapterNotInstalled(let kind): kind
    case .adapterSetupRequired(let error):
      error.focusKind ?? saved.sessions.first(where: { $0.id == "s1" })?.kind
    case .allFallbackCandidatesUnavailable, .other: nil
    }
  }
}

/// ハーネスタブの調停を起こす変更（ハーネス設定 6 項目とアダプタの使えるかどうかの変化）。
enum HarnessSettingsOrAdapterChangeTrigger: Equatable {
  case adapterAvailabilityChanged(Set<HarnessAgentKind>)
  case adapterCommandChanged(kind: HarnessAgentKind, scope: SettingsScope, workspaceId: UUID)
  case approvalPolicyChanged(scope: SettingsScope, workspaceId: UUID)
  case fallbackSettingsChanged(SettingID, scope: SettingsScope, workspaceId: UUID)

  static func from(
    settingID: SettingID, scope: SettingsScope, workspaceId: UUID
  ) -> HarnessSettingsOrAdapterChangeTrigger? {
    switch settingID {
    case .harnessAdapterCommandClaude:
      .adapterCommandChanged(kind: .claude, scope: scope, workspaceId: workspaceId)
    case .harnessAdapterCommandCodex:
      .adapterCommandChanged(kind: .codex, scope: scope, workspaceId: workspaceId)
    case .harnessAdapterCommandAgy:
      .adapterCommandChanged(kind: .agy, scope: scope, workspaceId: workspaceId)
    case .harnessApprovalPolicy:
      .approvalPolicyChanged(scope: scope, workspaceId: workspaceId)
    case .harnessFallbackThreshold, .harnessFallbackOverage:
      .fallbackSettingsChanged(settingID, scope: scope, workspaceId: workspaceId)
    default:
      nil
    }
  }

  /// 全 workspace のアダプタ診断を取り直して自動再接続を裁定する変更か（承認ポリシーはファイル I/O なしで反映し、
  /// 切替条件は判定材料の変更通知を経て、全候補不可で止まったタブを持つ workspace だけを診断し直す）。
  var reinspectAdapters: Bool {
    switch self {
    case .adapterAvailabilityChanged, .adapterCommandChanged: true
    case .approvalPolicyChanged, .fallbackSettingsChanged: false
    }
  }

  /// 使えるかどうかが変わり得る CLI。
  var changedAdapterKinds: Set<HarnessAgentKind> {
    switch self {
    case .adapterAvailabilityChanged(let kinds): kinds
    case .adapterCommandChanged(let kind, _, _): [kind]
    case .approvalPolicyChanged, .fallbackSettingsChanged: []
    }
  }

  func matchesWorkspace(_ workspaceId: UUID) -> Bool {
    switch self {
    case .adapterAvailabilityChanged:
      true
    case .adapterCommandChanged(_, let scope, let targetId),
      .approvalPolicyChanged(let scope, let targetId),
      .fallbackSettingsChanged(_, let scope, let targetId):
      scope == .global || workspaceId == targetId
    }
  }
}
