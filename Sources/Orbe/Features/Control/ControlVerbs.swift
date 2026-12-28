import Foundation

struct ControlVerb {
  typealias WindowHandler = (ControlTarget, ControlParams) throws(ControlError) -> Result<
    Any, ControlError
  >
  typealias ConnectionHandler = (ControlServer) -> (Any?, ControlParams, Connection) -> Void
  typealias SilentHandler = (ControlServer) -> (ControlParams) -> Void
  typealias JobsHandler = @MainActor (JobRunner, ControlParams) throws -> [String: Any]

  enum Reply {
    case window(WindowHandler)
    case connection(ConnectionHandler)
    case jobs(missing: String, JobsHandler)
    case silent(SilentHandler)
  }

  let params: [String: ControlParamType]
  let reply: Reply

  init(_ params: [String: ControlParamType], _ reply: Reply) {
    self.params = params
    self.reply = reply
  }

  init(_ reply: Reply) { self.init([:], reply) }
}

extension ControlServer {
  static let verbs = [jobDefinitionVerbs, jobRunVerbs].reduce(coreVerbs) { verbs, more in
    verbs.merging(more) { _, _ in preconditionFailure("動詞が 2 つの表にある") }
  }

  private static let coreVerbs: [String: ControlVerb] = [
    "list_workspaces": ControlVerb(.window(listWorkspaces)),
    "list_tabs": ControlVerb(["workspaceId": .workspaceId], .window(listTabs)),
    "list_agents": ControlVerb(["workspaceId": .workspaceId], .window(listAgents)),
    "get_tab_text": ControlVerb(["tabId": .int, "scrollback": .bool], .connection(getTabText)),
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
    "quit_for_update": ControlVerb(.connection(quitForUpdate)),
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
    "harness_priority_list": ControlVerb(.window(harnessPriorityList)),
    "harness_priority_set": ControlVerb(
      ["chain": .clearable(.objects)], .window(harnessPrioritySet)),
    "harness_priority_note_set": ControlVerb(
      ["cli": .string, "model": .string, "note": .clearable(.string)],
      .window(harnessPriorityNoteSet)),
    "harness_trust_list": ControlVerb(.window(harnessTrustList)),
    "harness_trust_revoke": ControlVerb(
      ["path": .absolutePath, "kind": .string], .window(harnessTrustRevoke)),
  ]
}
