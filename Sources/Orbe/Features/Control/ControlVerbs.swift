import Foundation

/// 制御 API の動詞 1 つ。受ける引数の鍵と型と、応え方を持つ。
struct ControlVerb {
  typealias WindowHandler = (ControlTarget, ControlParams) throws(ControlError) -> Result<
    Any, ControlError
  >
  typealias ConnectionHandler = (ControlServer) -> (Any?, ControlParams, Connection) -> Void
  typealias SilentHandler = (ControlServer) -> (ControlParams) -> Void
  typealias JobsHandler = @MainActor (JobRunner, ControlParams) throws -> [String: Any]

  enum Reply {
    /// ウィンドウ（target）を要する。main で実行し、無ければ -32000 no window。
    case window(WindowHandler)
    /// 接続ごとに自分で応える（待つ・ファイルを読む）。
    case connection(ConnectionHandler)
    /// ジョブ基盤が応える。使えるようになるのを待って、main で実行する。`missing` は、宛先が無いときの
    /// メッセージの主語（`job not found`）。
    case jobs(missing: String, JobsHandler)
    /// 応答を書かない（シェルの補完の打鍵ごとの通知）。断るべき要求は何もしない。
    case silent(SilentHandler)
  }

  let params: [String: ControlParamType]
  let reply: Reply

  init(_ params: [String: ControlParamType], _ reply: Reply) {
    self.params = params
    self.reply = reply
  }

  /// 引数を受けない動詞。
  init(_ reply: Reply) { self.init([:], reply) }
}

extension ControlServer {
  /// 動詞の表。受け口はここだけを引き、無い method は -32601（method 名だけで決まる）。行の鍵はハンドラが読む鍵と
  /// ちょうど同じで、MCP に出す道具の `inputSchema` の欄とも一致する（テストで縛る）。
  static let verbs = [jobDefinitionVerbs, jobRunVerbs].reduce(coreVerbs) { verbs, more in
    verbs.merging(more) { _, _ in preconditionFailure("動詞が 2 つの表にある") }
  }

  private static let coreVerbs: [String: ControlVerb] = [
    "list_workspaces": ControlVerb(.window(listWorkspaces)),
    "list_tabs": ControlVerb(["workspaceId": .workspaceId], .window(listTabs)),
    "list_agents": ControlVerb(["workspaceId": .workspaceId], .window(listAgents)),
    "get_tab_text": ControlVerb(["tabId": .int, "scrollback": .bool], .window(getTabText)),
    "send_text": ControlVerb(["tabId": .int, "text": .string], .window(sendText)),
    "send_key": ControlVerb(["tabId": .int, "key": .string], .window(sendKey)),
    "spawn": ControlVerb(
      ["workspaceId": .workspaceId, "cwd": .absolutePath, "command": .string, "select": .bool],
      .window(spawn)),
    "spawn_agent": ControlVerb(
      [
        "command": .string, "workspaceId": .workspaceId, "cwd": .absolutePath, "prompt": .string,
        "timeoutMs": .int,
      ], .connection(spawnAgent)),
    "resume_agent": ControlVerb(
      [
        "command": .string, "sessionId": .string, "workspaceId": .workspaceId, "cwd": .absolutePath,
        "timeoutMs": .int,
      ], .connection(resumeAgent)),
    "activate_workspace": ControlVerb(
      ["workspaceId": .workspaceId], .window(activateWorkspace)),
    "prompt_agent": ControlVerb(
      ["tabId": .int, "text": .string, "timeoutMs": .int], .connection(promptAgent)),
    "wait_for_event": ControlVerb(
      ["tabId": .int, "kinds": .strings, "value": .string, "after": .int, "timeoutMs": .int],
      .connection(waitForEvent)),
    "session_log": ControlVerb(
      ["since": .string, "until": .string, "limit": .int, "sessionId": .string],
      .connection(sessionLog)),
    "restore_sessions": ControlVerb(["sessionIds": .strings], .window(restoreSessions)),
    "focus_tab": ControlVerb(["tabId": .int], .window(focusTab)),
    "close_tab": ControlVerb(["tabId": .int], .window(closeTab)),
    "open_file": ControlVerb(["tabId": .int, "path": .string], .window(openFile)),
    "open_diff": ControlVerb(
      ["tabId": .int, "path": .string, "kind": .string], .window(openDiff)),
    "config_list": ControlVerb(["workspaceId": .workspaceId], .window(configList)),
    "config_set": ControlVerb(
      ["key": .string, "value": .any, "scope": .string, "workspaceId": .workspaceId],
      .window(configSet)),
    "create_workspace": ControlVerb(
      ["name": .string, "rootPath": .absolutePath], .window(createWorkspace)),
    "rename_workspace": ControlVerb(
      ["workspaceId": .workspaceId, "name": .string], .window(renameWorkspace)),
    "set_workspace_root": ControlVerb(
      ["workspaceId": .workspaceId, "rootPath": .absolutePath], .window(setWorkspaceRoot)),
    "remove_workspace": ControlVerb(["workspaceId": .workspaceId], .window(removeWorkspace)),
    "report_agent": ControlVerb(
      [
        "tabId": .int, "agent": .string, "state": .string, "sessionId": .string,
        "message": .string, "messageSource": .string, "reason": .string,
      ], .window(reportAgent)),
    "completion_update": ControlVerb(
      ["tabId": .int, "buffer": .string, "cursor": .int], .silent(completionUpdate)),
    "completion_end": ControlVerb(["tabId": .int], .silent(completionEnd)),
    "completion_accept": ControlVerb(
      ["tabId": .int, "advance": .bool], .connection(completionAccept)),
    "harness_status": ControlVerb(
      ["workspaceId": .workspaceId, "dir": .absolutePath], .window(harnessStatus)),
    "harness_plugin_list": ControlVerb(
      ["workspaceId": .workspaceId, "dir": .absolutePath], .window(harnessPluginList)),
    "harness_plugin_set": ControlVerb(
      [
        "plugin": .string, "enabled": .clearable(.bool), "scope": .string,
        "workspaceId": .workspaceId,
      ], .window(harnessPluginSet)),
    "harness_role_list": ControlVerb(
      ["workspaceId": .workspaceId, "dir": .absolutePath], .window(harnessRoleList)),
    "harness_priority_list": ControlVerb(
      ["workspaceId": .workspaceId, "dir": .absolutePath], .window(harnessPriorityList)),
    "harness_priority_set": ControlVerb(
      [
        "role": .string, "chain": .clearable(.objects), "scope": .string,
        "workspaceId": .workspaceId,
      ], .window(harnessPrioritySet)),
    "harness_trust_list": ControlVerb(.window(harnessTrustList)),
    "harness_trust_revoke": ControlVerb(
      ["path": .absolutePath, "kind": .string], .window(harnessTrustRevoke)),
  ]
}
