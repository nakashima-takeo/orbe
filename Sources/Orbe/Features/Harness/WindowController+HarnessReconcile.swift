import Foundation

/// ハーネス設定・アダプタ変更後の単一調停口。0 ターン目ドラフトの環境と未明示項目を最新へそろえ、
/// アダプタ起因で止まったタブは条件がそろえば 1 回の操作で自動再接続する。
extension WindowController {
  /// 戻り値は 1 枚以上のタブで自動再接続を実際に開始したか。
  @MainActor
  @discardableResult
  func reconcileHarnessTabsAfterChange(_ trigger: HarnessSettingsOrAdapterChangeTrigger) -> Bool {
    guard !isTerminatingHarness else { return false }
    let didStartAutoRetry: Bool
    if trigger.reinspectAdapters {
      let inspections = inspectHarnessWorkspaces(for: trigger)
      var handledTabIds: Set<ObjectIdentifier> = []
      didStartAutoRetry = autoRetryHarnessCandidates(
        trigger, inspections: inspections, handledTabIds: &handledTabIds)
      refreshFreshHarnessTabs(inspections: inspections, excluding: handledTabIds)
    } else {
      refreshDraftSettingsWithoutInspection(trigger)
      didStartAutoRetry = false
    }
    if let activeTab { syncOpenHarnessPalettes(for: activeTab) }
    return didStartAutoRetry
  }

  /// 既定モデル・承認ポリシーだけの変更。アダプタ診断は保ったまま（ファイル I/O なし）ドラフトへ反映する。
  @MainActor
  private func refreshDraftSettingsWithoutInspection(
    _ trigger: HarnessSettingsOrAdapterChangeTrigger
  ) {
    for workspace in workspaces where trigger.matchesWorkspace(workspace.id) {
      let settings = settingsStore.effective(override: workspace.settingsOverride)
      for tab in workspace.tabs {
        guard let body = tab.harnessBody, !body.isClosed, let current = body.draftEnvironment
        else { continue }
        body.updateDraftEnvironment(
          HarnessDraftEnvironment(
            defaultModels: settings.harnessDefaultModels,
            adapterStatuses: current.adapterStatuses),
          implicitApprovalPolicy: .set(settings[SettingKeys.harnessApprovalPolicy]))
      }
    }
  }

  /// 対象 workspace ごとの最新診断（`.fresh` タブを持つ workspace だけを 1 回の `ShellPATH` で調べる）。
  @MainActor
  private func inspectHarnessWorkspaces(
    for trigger: HarnessSettingsOrAdapterChangeTrigger
  ) -> [ObjectIdentifier: HarnessWorkspaceInspection] {
    let targets = workspaces.filter { workspace in
      trigger.matchesWorkspace(workspace.id)
        && workspace.tabs.contains { $0.harnessBody?.draftConfig != nil }
    }
    guard !targets.isEmpty else { return [:] }
    let path = harnessAdapterResolver.pathProvider()
    var result: [ObjectIdentifier: HarnessWorkspaceInspection] = [:]
    for workspace in targets {
      let settings = settingsStore.effective(override: workspace.settingsOverride)
      let environment = inspectDraftEnvironment(for: settings, path: path)
      result[ObjectIdentifier(workspace)] = HarnessWorkspaceInspection(
        settings: settings,
        environment: environment,
        defaultKindResult: HarnessAdapterResolver.resolveDefaultKind(
          from: environment.adapterStatuses, settings: settings))
    }
    return result
  }

  /// 自動再接続の候補（アダプタ設定へ遷移した元のタブと前面タブ）を裁定する。
  @MainActor
  private func autoRetryHarnessCandidates(
    _ trigger: HarnessSettingsOrAdapterChangeTrigger,
    inspections: [ObjectIdentifier: HarnessWorkspaceInspection],
    handledTabIds: inout Set<ObjectIdentifier>
  ) -> Bool {
    var seen: Set<ObjectIdentifier> = []
    let candidates = [pendingAdapterRetryTab, activeTab].compactMap { tab -> WorkspaceTab? in
      guard let tab, seen.insert(ObjectIdentifier(tab)).inserted else { return nil }
      return tab
    }
    var didStartAutoRetry = false
    for tab in candidates {
      guard tab.activated, let body = tab.harnessBody, !body.isClosed, !body.isConnecting,
        let wsIndex = store.workspaceIndex(of: tab)
      else { continue }
      let workspace = workspaces[wsIndex]
      guard trigger.matchesWorkspace(workspace.id) else { continue }
      let started: Bool
      switch body.binding {
      case .saved:
        guard
          canAutoRetrySavedTab(
            binding: body.binding, trigger: trigger, settings: harnessTabSettings(for: tab))
        else { continue }
        retryHarnessConnect(for: tab)
        started = body.isConnecting
      case .fresh(let draft, _, let failure?) where failure.adapterError != nil:
        guard let inspection = inspections[ObjectIdentifier(workspace)],
          Self.canAutoRetryFreshTab(draft: draft, trigger: trigger, inspection: inspection)
        else { continue }
        handledTabIds.insert(ObjectIdentifier(tab))
        let outcome = autoRetryFreshTab(
          tab, body: body, draft: draft, workspace: workspace, inspection: inspection)
        if outcome == .returnedToDraft, tab === pendingAdapterRetryTab {
          pendingAdapterRetryTab = nil
        }
        started = outcome == .started
      default:
        continue
      }
      if started {
        didStartAutoRetry = true
        if tab === pendingAdapterRetryTab { pendingAdapterRetryTab = nil }
      }
    }
    return didStartAutoRetry
  }

  private enum FreshAutoRetryOutcome {
    case started
    /// 送信せず失敗を解除してドラフトへ戻した。
    case returnedToDraft
    /// 接続を開始できなかった（失敗と入力欄の内容は保つ）。
    case notStarted
  }

  /// 失敗した初回入力を入力欄に保ったままなら、その原文で接続をやり直す。書き換え中・変換中・空・`/model` なら
  /// 送信せず、失敗を解除してドラフトへ戻すだけにする（書きかけを奪わない）。
  @MainActor
  private func autoRetryFreshTab(
    _ tab: WorkspaceTab,
    body: HarnessTabBody,
    draft: HarnessDraftConfig,
    workspace: Workspace,
    inspection: HarnessWorkspaceInspection
  ) -> FreshAutoRetryOutcome {
    let resolvedDefaultKind = try? inspection.defaultKindResult.get()
    let approvalPolicy = inspection.settings[SettingKeys.harnessApprovalPolicy]
    guard let stream = body.hostView.streamModel, let raw = stream.autoRetryFreshInput() else {
      body.updateDraftEnvironment(
        inspection.environment, implicitKind: .set(resolvedDefaultKind),
        implicitApprovalPolicy: .set(approvalPolicy), resolveFailure: { _, _, _ in nil })
      return .returnedToDraft
    }
    var nextDraft = draft
    nextDraft.applyImplicit(
      resolvedKind: .set(resolvedDefaultKind), approvalPolicy: .set(approvalPolicy))
    startFreshHarnessConnect(
      body: body, tab: tab, workspace: workspace, overrideDraft: nextDraft,
      pendingFirstInput: raw, preinspectedEnvironment: inspection.environment)
    guard body.isConnecting else { return .notStarted }
    stream.clearComposerForAutoRetry()
    return .started
  }

  /// 自動再接続の対象にならなかった `.fresh` タブへ最新環境を反映し、失敗バナーを整合させる。
  @MainActor
  private func refreshFreshHarnessTabs(
    inspections: [ObjectIdentifier: HarnessWorkspaceInspection],
    excluding handledTabIds: Set<ObjectIdentifier>
  ) {
    for workspace in workspaces {
      guard let inspection = inspections[ObjectIdentifier(workspace)] else { continue }
      let resolvedDefaultKind = try? inspection.defaultKindResult.get()
      for tab in workspace.tabs where !handledTabIds.contains(ObjectIdentifier(tab)) {
        guard let body = tab.harnessBody, !body.isClosed else { continue }
        body.updateDraftEnvironment(
          inspection.environment,
          implicitKind: .set(resolvedDefaultKind),
          implicitApprovalPolicy: .set(inspection.settings[SettingKeys.harnessApprovalPolicy])
        ) { updatedDraft, currentFailure, kindChanged in
          Self.resolveFreshFailure(
            updatedDraft: updatedDraft, environment: inspection.environment,
            defaultKindResult: inspection.defaultKindResult, currentFailure: currentFailure,
            kindChanged: kindChanged)
        }
      }
    }
  }

  private static func canAutoRetryFreshTab(
    draft: HarnessDraftConfig,
    trigger: HarnessSettingsOrAdapterChangeTrigger,
    inspection: HarnessWorkspaceInspection
  ) -> Bool {
    let statuses = inspection.environment.adapterStatuses
    if draft.kindIsExplicit, let required = draft.kind {
      guard let changed = trigger.changedAdapterKind else { return false }
      return changed == required && statuses[required]?.isAvailable == true
    }
    guard let target = try? inspection.defaultKindResult.get(),
      statuses[target]?.isAvailable == true
    else { return false }
    if case .defaultAgentChanged = trigger { return true }
    return trigger.changedAdapterKind == target
  }

  private func canAutoRetrySavedTab(
    binding: HarnessTabBinding,
    trigger: HarnessSettingsOrAdapterChangeTrigger,
    settings: EffectiveSettings
  ) -> Bool {
    let requiredKind: HarnessAgentKind?
    switch binding {
    case .saved(_, failure: .adapterNotInstalled(let missingKind)):
      requiredKind = missingKind
    case .saved(let saved, failure: .adapterSetupRequired(let error)):
      requiredKind = error.focusKind ?? saved.sessions.first(where: { $0.id == "s1" })?.kind
    default:
      requiredKind = nil
    }
    guard let requiredKind, trigger.changedAdapterKind == requiredKind else { return false }
    return (try? harnessAdapterResolver.resolveCommand(for: requiredKind, settings: settings))
      != nil
  }
}

/// 調停 1 回分の workspace 診断（実効設定・ドラフト環境・既定 CLI の解決結果）。
struct HarnessWorkspaceInspection {
  let settings: EffectiveSettings
  let environment: HarnessDraftEnvironment
  let defaultKindResult: Result<HarnessAgentKind, HarnessAdapterError>
}

/// ハーネスタブの調停を起こす変更（ハーネス設定 8 項目とアダプタの導入完了）。
enum HarnessSettingsOrAdapterChangeTrigger: Equatable {
  case adapterAvailable(HarnessAgentKind)
  case adapterCommandChanged(kind: HarnessAgentKind, scope: SettingsScope, workspaceId: UUID)
  case defaultAgentChanged(scope: SettingsScope, workspaceId: UUID)
  case defaultModelChanged(kind: HarnessAgentKind, scope: SettingsScope, workspaceId: UUID)
  case approvalPolicyChanged(scope: SettingsScope, workspaceId: UUID)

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
    case .harnessDefaultAgent:
      .defaultAgentChanged(scope: scope, workspaceId: workspaceId)
    case .harnessDefaultModelClaude:
      .defaultModelChanged(kind: .claude, scope: scope, workspaceId: workspaceId)
    case .harnessDefaultModelCodex:
      .defaultModelChanged(kind: .codex, scope: scope, workspaceId: workspaceId)
    case .harnessDefaultModelAgy:
      .defaultModelChanged(kind: .agy, scope: scope, workspaceId: workspaceId)
    case .harnessApprovalPolicy:
      .approvalPolicyChanged(scope: scope, workspaceId: workspaceId)
    default:
      nil
    }
  }

  /// アダプタ診断を取り直す変更か（既定モデル・承認ポリシーだけの変更はファイル I/O なしで反映する）。
  var reinspectAdapters: Bool {
    switch self {
    case .adapterAvailable, .adapterCommandChanged, .defaultAgentChanged: true
    case .defaultModelChanged, .approvalPolicyChanged: false
    }
  }

  /// 導入・コマンド変更で利用可否が変わり得る CLI（それ以外の変更は `nil`）。
  var changedAdapterKind: HarnessAgentKind? {
    switch self {
    case .adapterAvailable(let kind), .adapterCommandChanged(let kind, _, _): kind
    case .defaultAgentChanged, .defaultModelChanged, .approvalPolicyChanged: nil
    }
  }

  func matchesWorkspace(_ workspaceId: UUID) -> Bool {
    switch self {
    case .adapterAvailable:
      true
    case .adapterCommandChanged(_, let scope, let targetId),
      .defaultAgentChanged(let scope, let targetId),
      .defaultModelChanged(_, let scope, let targetId),
      .approvalPolicyChanged(let scope, let targetId):
      scope == .global || workspaceId == targetId
    }
  }
}
