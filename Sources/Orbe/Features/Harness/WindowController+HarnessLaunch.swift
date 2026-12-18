import Foundation

/// ハーネスタブの新規起動（0 ターン目ドラフト待機・初回入力付き即接続）・初回接続の単一経路・中断・再試行・
/// 既定再開接続・アダプタ launcher 結線。
extension WindowController {
  @discardableResult
  func launchHarnessTab(
    workspaceIndex: Int,
    cwd: String?,
    firstInput: String?,
    selects: Bool = true
  ) -> OpenedTab? {
    let conversationId = UUID()
    guard !isTerminatingHarness, workspaces.indices.contains(workspaceIndex),
      !store.containsHarnessConversation(conversationId)
    else { return nil }
    let ws = workspaces[workspaceIndex]
    let initialCwd = cwd ?? store.baseDirectory(inWorkspaceAt: workspaceIndex)
    let (draft, environment) = makeInitialDraft(for: ws)
    let tab = WorkspaceTab(
      harnessConversationId: conversationId,
      cwd: initialCwd,
      group: group(for: initialCwd, in: ws),
      translucency: chromeTranslucency,
      binding: .fresh(draft: draft, environment: environment)
    )
    _ = wire(tab)
    let opened = place(
      tab, workspaceIndex: workspaceIndex, selection: selects ? .tab : .unselected)
    let normalizedInput = firstInput.flatMap {
      $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0
    }
    if let normalizedInput, let body = tab.harnessBody {
      MainActor.assumeIsolated {
        startFreshHarnessConnect(
          body: body, tab: tab, workspace: ws, pendingFirstInput: normalizedInput,
          preinspectedEnvironment: environment)
      }
    }
    return opened
  }

  /// 新規タブ・空会話復元の 0 ターン目ドラフト初期値（未明示の CLI・承認ポリシーと、その時点の環境）。
  func makeInitialDraft(for workspace: Workspace?) -> (HarnessDraftConfig, HarnessDraftEnvironment)
  {
    let settings = settingsStore.effective(override: workspace?.settingsOverride)
    let environment = inspectDraftEnvironment(for: settings)
    let initialKind = try? HarnessAdapterResolver.resolveDefaultKind(
      from: environment.adapterStatuses, settings: settings
    ).get()
    let draft = HarnessDraftConfig(
      kind: initialKind, approvalPolicy: settings[SettingKeys.harnessApprovalPolicy])
    return (draft, environment)
  }

  /// 3 CLI のアダプタ診断と CLI 別既定モデルを 1 回の `ShellPATH` で取得する。
  func inspectDraftEnvironment(
    for settings: EffectiveSettings,
    path: String? = nil
  ) -> HarnessDraftEnvironment {
    let resolver = harnessAdapterResolver
    let shellPATH = path ?? resolver.pathProvider()
    let statuses = Dictionary(
      uniqueKeysWithValues: HarnessAgentKind.allCases.map {
        ($0, resolver.inspect(for: $0, settings: settings, path: shellPATH))
      })
    return HarnessDraftEnvironment(
      defaultModels: settings.harnessDefaultModels, adapterStatuses: statuses)
  }

  /// ドラフトの初回送信。実際に接続タスクを開始できたときだけ `true` を返す。
  @MainActor
  func submitFreshFirstInput(_ raw: String, for tab: WorkspaceTab) -> Bool {
    guard !isTerminatingHarness, let body = tab.harnessBody, !body.isClosed,
      !body.isConnecting, case .fresh = body.binding,
      let wsIndex = store.workspaceIndex(of: tab)
    else { return false }
    startFreshHarnessConnect(
      body: body, tab: tab, workspace: workspaces[wsIndex], pendingFirstInput: raw)
    return body.isConnecting
  }

  /// 初回接続の単一経路。接続前に対象 CLI を同期で確定し、アダプタの未導入・設定エラーは接続中を経由せず
  /// 失敗として確定する。診断を通ったときだけ非同期接続へ進む。
  @MainActor
  func startFreshHarnessConnect(
    body: HarnessTabBody,
    tab: WorkspaceTab?,
    workspace: Workspace,
    overrideDraft: HarnessDraftConfig? = nil,
    pendingFirstInput: String? = nil,
    preinspectedEnvironment: HarnessDraftEnvironment? = nil
  ) {
    guard !body.isClosed, !harnessHubRegistry.isTerminating,
      var draft = overrideDraft ?? body.draftConfig
    else { return }
    let settings = settingsStore.effective(override: workspace.settingsOverride)
    let environment = preinspectedEnvironment ?? inspectDraftEnvironment(for: settings)
    draft.applyImplicit(approvalPolicy: .set(settings[SettingKeys.harnessApprovalPolicy]))
    let resolvedKind: HarnessAgentKind
    if draft.kindIsExplicit, let explicitKind = draft.kind {
      resolvedKind = explicitKind
    } else {
      switch HarnessAdapterResolver.resolveDefaultKind(
        from: environment.adapterStatuses, settings: settings)
      {
      case .success(let kind):
        draft.applyImplicit(resolvedKind: .set(kind))
        resolvedKind = kind
      case .failure(let error):
        draft.applyImplicit(resolvedKind: .set(nil))
        body.failFreshConnectImmediately(
          draft: draft, environment: environment, failure: .from(error),
          pendingFirstInput: pendingFirstInput)
        return
      }
    }
    if let error = environment.adapterStatuses[resolvedKind]?.resolutionError {
      body.failFreshConnectImmediately(
        draft: draft, environment: environment, failure: .from(error),
        pendingFirstInput: pendingFirstInput)
      return
    }
    startHarnessConnect(
      mode: .fresh(draft: draft, kind: resolvedKind, environment: environment),
      body: body, tab: tab, workspace: workspace, pendingFirstInput: pendingFirstInput)
  }

  /// 初回接続中の中断。同じターンで接続中のハブを停止へ移し（直後の再送信と衝突させない）、
  /// 未送信の初回入力を入力欄へ戻して、接続中に変わった設定・環境を引き取ったドラフトへ戻す。
  @MainActor
  func cancelFreshHarnessConnect(for tab: WorkspaceTab) {
    guard let body = tab.harnessBody, !body.isClosed, case .fresh = body.binding,
      body.isConnecting
    else { return }
    let settings = harnessTabSettings(for: tab)
    let latestEnvironment = inspectDraftEnvironment(for: settings)
    let resolvedDefaultKind = try? HarnessAdapterResolver.resolveDefaultKind(
      from: latestEnvironment.adapterStatuses, settings: settings
    ).get()
    harnessHubRegistry.beginShutdown(conversationId: body.conversationId.uuidString)
    body.cancelFreshConnect(
      refreshedEnvironment: latestEnvironment,
      implicitKind: .set(resolvedDefaultKind),
      implicitApprovalPolicy: .set(settings[SettingKeys.harnessApprovalPolicy]))
  }

  @MainActor
  func startHarnessResumeIfNeeded(
    saved: HarnessSavedConversation,
    body: HarnessTabBody,
    tab: WorkspaceTab?,
    workspace: Workspace?
  ) {
    startHarnessConnect(
      mode: .resume(saved: saved, customConnector: harnessResumeConnector),
      body: body, tab: tab, workspace: workspace)
  }

  @MainActor
  func retryHarnessConnect(for tab: WorkspaceTab) {
    guard tab.activated, let body = tab.harnessBody, !body.isClosed, !isTerminatingHarness,
      !body.isConnecting, let index = store.workspaceIndex(of: tab)
    else { return }
    let workspace = workspaces[index]
    switch body.binding {
    case .fresh(_, _, .some):
      body.hostView.streamModel?.submitComposer()
    case .saved(let saved, _):
      startHarnessResumeIfNeeded(saved: saved, body: body, tab: tab, workspace: workspace)
    case .failed:
      loadAndBindConversation(body: body, tab: tab, workspace: workspace)
    case .fresh(_, _, .none), .dormant, .live, .unavailable:
      break
    }
  }

  func makeHarnessAdapterLauncher(for workspace: Workspace) -> HarnessAdapterLauncher {
    harnessRuntime.adapterResolver.makeLauncher { [weak self, weak workspace] in
      guard let self else { return EffectiveSettings(SettingsLayer()) }
      return self.settingsStore.effective(override: workspace?.settingsOverride)
    }
  }

  /// タブが属する workspace の実効設定（workspace から外れていればグローバル）。
  func harnessTabSettings(for tab: WorkspaceTab) -> EffectiveSettings {
    let override = store.workspaceIndex(of: tab).flatMap { workspaces[$0].settingsOverride }
    return settingsStore.effective(override: override)
  }
}
