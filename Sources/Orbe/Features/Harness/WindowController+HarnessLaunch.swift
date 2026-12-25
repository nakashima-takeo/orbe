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
    let (draft, inspection) = makeInitialDraft(for: ws)
    let tab = WorkspaceTab(
      harnessConversationId: conversationId,
      cwd: initialCwd,
      group: group(for: initialCwd, in: ws),
      translucency: chromeTranslucency,
      binding: .fresh(draft: draft, environment: inspection.environment)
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
          body: body, tab: tab, workspace: ws, pendingFirstInput: .composer(normalizedInput),
          preinspected: inspection)
      }
    }
    return opened
  }

  /// 新規タブ・空会話復元の 0 ターン目ドラフト初期値と、その時点の診断。
  func makeInitialDraft(
    for workspace: Workspace?
  ) -> (HarnessDraftConfig, HarnessWorkspaceInspection) {
    let inspection = inspectHarnessWorkspace(workspace)
    return (inspection.makeInitialDraft(), inspection)
  }

  /// workspace の実効設定に対する 3 CLI のアダプタ診断と、起動時解決の材料。
  func inspectHarnessWorkspace(
    _ workspace: Workspace?,
    path: String? = nil
  ) -> HarnessWorkspaceInspection {
    let settings = settingsStore.effective(override: workspace?.settingsOverride)
    return MainActor.assumeIsolated {
      .make(
        settings: settings, workspaceId: workspace?.id, runtime: harnessRuntime,
        adapterStatuses: harnessRuntime.inspectAdapters(settings: settings, path: path))
    }
  }

  /// ドラフトの初回送信。実際に接続タスクを開始できたときだけ `true` を返す。
  @MainActor
  func submitFreshFirstInput(_ input: HarnessHumanInput, for tab: WorkspaceTab) -> Bool {
    guard !isTerminatingHarness, let body = tab.harnessBody, !body.isClosed,
      !body.isConnecting, case .fresh = body.binding,
      let wsIndex = store.workspaceIndex(of: tab)
    else { return false }
    startFreshHarnessConnect(
      body: body, tab: tab, workspace: workspaces[wsIndex], pendingFirstInput: input)
    return body.isConnecting
  }

  /// 初回接続の単一経路。接続前に起動先を同期で解決する。選択中のモデルが使えなければ全体の優先順の先頭から
  /// 利用可能な候補へフォールバックし（ドラフトと直近選択は書き換えない）、アダプタの未導入・設定エラーや全候補不可は
  /// 接続中を経由せず失敗として確定する。送信を始めたドラフトの CLI とモデルの選択は、ここで固定する。
  @MainActor
  func startFreshHarnessConnect(
    body: HarnessTabBody,
    tab: WorkspaceTab?,
    workspace: Workspace,
    overrideDraft: HarnessDraftConfig? = nil,
    pendingFirstInput: HarnessHumanInput? = nil,
    preinspected: HarnessWorkspaceInspection? = nil
  ) {
    guard !body.isClosed, !harnessHubRegistry.isTerminating,
      var draft = overrideDraft ?? body.draftConfig
    else { return }
    let inspection = preinspected ?? inspectHarnessWorkspace(workspace)
    let environment = inspection.environment
    draft.fillUnresolvedKind(from: inspection.makeInitialDraft())
    draft.fixSelection()
    draft.applyImplicitApprovalPolicy(inspection.approvalPolicy)
    let target: HarnessConnectTarget
    switch inspection.resolveRootLaunch(for: draft) {
    case .launch(let kind, let model, _, _):
      target = HarnessConnectTarget(kind: kind, model: model)
    case .adapterError(let error):
      body.failFreshConnectImmediately(
        draft: draft, environment: environment, failure: .from(error),
        pendingFirstInput: pendingFirstInput)
      return
    case .allCandidatesUnavailable(let resolution):
      body.failFreshConnectImmediately(
        draft: draft, environment: environment,
        failure: .allFallbackCandidatesUnavailable(resolution),
        pendingFirstInput: pendingFirstInput)
      return
    }
    startHarnessConnect(
      mode: .fresh(draft: draft, target: target, environment: environment),
      body: body, tab: tab, workspace: workspace, pendingFirstInput: pendingFirstInput)
  }

  /// 初回接続中の中断。同じターンで接続中のハブを停止へ移し（直後の再送信と衝突させない）、
  /// 未送信の初回入力を出どころへ戻して、接続中に変わった設定・環境を引き取ったドラフトへ戻す。
  @MainActor
  func cancelFreshHarnessConnect(for tab: WorkspaceTab) {
    guard let body = tab.harnessBody, !body.isClosed, case .fresh = body.binding,
      body.isConnecting
    else { return }
    let inspection = inspectHarnessWorkspace(store.workspaceIndex(of: tab).map { workspaces[$0] })
    harnessHubRegistry.beginShutdown(conversationId: body.conversationId.uuidString)
    body.cancelFreshConnect(refreshedBy: inspection)
  }

  /// ジョブの実行が使っている会話は、つながずに待つ。
  @MainActor
  func startHarnessResumeIfNeeded(
    saved: HarnessSavedConversation,
    body: HarnessTabBody,
    tab: WorkspaceTab?,
    workspace: Workspace?
  ) {
    if isUsedByJobRun(body.conversationId) {
      body.awaitJob(saved)
      return
    }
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
      body.hostView.streamModel?.retryFreshInput()
    case .saved(let saved, _):
      startHarnessResumeIfNeeded(saved: saved, body: body, tab: tab, workspace: workspace)
    case .failed:
      loadAndBindConversation(body: body, tab: tab, workspace: workspace)
    case .fresh(_, _, .none), .dormant, .awaitingJob, .live, .unavailable:
      break
    }
  }

  @MainActor
  func makeHarnessAdapterLauncher(for workspace: Workspace) -> HarnessAdapterLauncher {
    harnessRuntime.makeAdapterLauncher { [weak self, weak workspace] in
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
