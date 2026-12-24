import AppKit

/// 制御チャネルのエージェント起動（`spawn_agent` / `resume_agent`）。spawn_agent は GUI の
/// Cmd+Shift+A / Cmd+Shift+C と同じ経路（`openTab` ＋ 解決済み絶対パスまたはカスタム起動コマンド ＋ login shell の PATH）を、
/// resume_agent は復元・⇧⌘T と同じ休眠のタブの起床（`openResumedTab`）を通る——起動のされ方が
/// 経路ごとに割れると、「GUI からは動くが CLI からは動かない」という形で後から必ず出る。
extension WindowController {
  /// 対象 workspace で利用可能なエージェントを新タブで起こす（制御 API の spawn_agent）。command 省略時は対象
  /// workspace の実効 `default-agent` を `AgentLauncher.resolveDefault` で解く（GUI の Cmd+Shift+C
  /// と同じ 1 規則。違うのは入力がアクティブ WS ではなく**対象 WS** の実効設定であることだけ）。`prompt` は
  /// `AgentCatalog.startCommand` の最初の入力の席へ置く。
  func controlSpawnAgent(command: String?, workspaceId: UUID?, cwd: String?, prompt: String?)
    -> Result<AgentLaunch, ControlError>
  {
    if let rejection = ControlDirectory.rejection("cwd", cwd) { return .failure(rejection) }
    let firstInput = prompt.flatMap { $0.isEmpty ? nil : $0 }
    return resolveAgentLaunch(command: command, workspaceId: workspaceId).flatMap { target in
      launchAgentTab(
        target, command: AgentCatalog.startCommand(target.agent, firstInput: firstInput),
        cwd: cwd, startedWithInput: firstInput != nil)
    }
  }

  /// 既存セッションを resume してエージェントを新タブで起こす（制御 API の resume_agent）。再開は休眠のタブの起床と
  /// 同じ組み立て（`openResumedTab`）を通る。その会話が既に生きているタブで
  /// 開いていれば、新しく起こさずそのタブを返す（同じ会話を 2 つの claude が同時に書くと記録が混ざる）。
  /// 既存ライブタブ再利用時はそのタブが所属する workspace の実効設定から `agent` を解決し、
  /// 応答の `workspaceId` と `agent` を常に同一 workspace 由来に揃える。
  func controlResumeAgent(command: String, sessionId: String, workspaceId: UUID?, cwd: String?)
    -> Result<AgentLaunch, ControlError>
  {
    if let rejection = ControlDirectory.rejection("cwd", cwd) { return .failure(rejection) }
    guard AgentCatalog.isSafeSessionId(sessionId) else {
      return .failure(ControlError(code: -32602, message: "invalid sessionId"))
    }
    guard AgentCatalog.profile(command) != nil else {
      return .failure(ControlError(code: -32602, message: "agent not detected: \(command)"))
    }
    if let workspaceId, !workspaces.contains(where: { $0.id == workspaceId }) {
      return .failure(ControlError(code: -32004, message: "workspace not found"))
    }

    let session = AgentSession(command: command, sessionId: sessionId)
    if let open = store.allTabs().first(where: {
      guard let terminal = $0.tab.terminalBody else { return false }
      return !terminal.isDormant && terminal.agentSlot.session == session
    }) {
      let openWorkspace = workspaces[open.workspaceIndex]
      let resolved = availableAgents(in: openWorkspace).first { $0.command == command }
      let state = open.tab.agentState
      return .success(
        AgentLaunch(
          tabId: open.tab.id, workspaceId: openWorkspace.id,
          command: command, agent: resolved,
          readyAsOpened: state == "idle" || state == "done"))
    }

    return resolveAgentLaunch(command: command, workspaceId: workspaceId).flatMap { target in
      guard
        let opened = openResumedTab(
          session, workspaceIndex: target.workspaceIndex, cwd: cwd)
      else {
        return .failure(ControlError(code: -32000, message: "spawn failed"))
      }
      return .success(
        AgentLaunch(tabId: opened.tabId, workspaceId: opened.workspaceId, agent: target.agent))
    }
  }

  /// `spawn_agent` / `resume_agent` が共有する解決結果（起動先 workspace と起動する agent）。
  private struct AgentLaunchTarget {
    let workspaceIndex: Int
    let agent: ResolvedAgent
  }

  /// 対象 workspace と agent を解決する。workspaceId 未知は -32004、未検出・未設定 command は -32602、
  /// デフォルトが解けない（利用可能ゼロ）は -32000。
  private func resolveAgentLaunch(command: String?, workspaceId: UUID?) -> Result<
    AgentLaunchTarget, ControlError
  > {
    let index: Int
    if let workspaceId {
      guard let found = workspaces.firstIndex(where: { $0.id == workspaceId }) else {
        return .failure(ControlError(code: -32004, message: "workspace not found"))
      }
      index = found
    } else {
      index = activeWorkspace
    }

    let ws = workspaces[index]
    if let command {
      let available = availableAgents(in: ws)
      guard let agent = available.first(where: { $0.command == command }) else {
        return .failure(
          ControlError(code: -32602, message: "agent not detected: \(command)"))
      }
      return .success(AgentLaunchTarget(workspaceIndex: index, agent: agent))
    }

    guard let agent = resolveDefaultAgent(in: ws) else {
      return .failure(ControlError(code: -32000, message: "no agent detected"))
    }
    return .success(AgentLaunchTarget(workspaceIndex: index, agent: agent))
  }

  /// 解決済みの起動先へ 1 タブ起こす。env は `AgentLauncher.launchEnvironment`（login shell の
  /// PATH）で、GUI 起動と同じ解決をエージェントの子プロセスにも保証する。
  private func launchAgentTab(
    _ target: AgentLaunchTarget, command: String, cwd: String?, startedWithInput: Bool
  ) -> Result<AgentLaunch, ControlError> {
    guard
      let opened = openTab(
        workspaceIndex: target.workspaceIndex, cwd: cwd, command: command,
        env: agentLauncher.launchEnvironment)
    else {
      return .failure(ControlError(code: -32000, message: "spawn failed"))
    }
    return .success(
      AgentLaunch(
        tabId: opened.tabId, workspaceId: opened.workspaceId, agent: target.agent,
        startedWithInput: startedWithInput))
  }
}
