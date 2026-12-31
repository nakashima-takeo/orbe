import Foundation

struct ControlVerb {
  typealias Handler<Receiver> = (Receiver, ControlParams) throws(ControlError) -> Result<
    Any, ControlError
  >
  typealias ConnectionHandler = (ControlServer) -> (Any?, ControlParams, Connection) -> Void
  typealias SilentHandler = (ControlScreen, ControlParams) -> Void
  typealias TaskHandler =
    @MainActor (ControlTarget, ControlParams) async throws(ControlError) ->
    Result<Any, ControlError>
  typealias JobsHandler = @MainActor (JobRunner, ControlParams) throws -> [String: Any]

  enum Reply {
    case session(Handler<ControlTarget>)
    case screen(Handler<ControlScreen>)
    case task(TaskHandler)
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
  static let verbs = [harnessPluginRegistrationVerbs, jobDefinitionVerbs, jobRunVerbs]
    .reduce(coreVerbs) { verbs, more in
      verbs.merging(more) { _, _ in preconditionFailure("動詞が 2 つの表にある") }
    }

  private static let coreVerbs: [String: ControlVerb] = [
    "list_workspaces": ControlVerb(.session(listWorkspaces)),
    "list_tabs": ControlVerb(["workspaceId": .workspaceId], .session(listTabs)),
    "list_agents": ControlVerb(["workspaceId": .workspaceId], .session(listAgents)),
    "get_tab_text": ControlVerb(["tabId": .int, "scrollback": .bool], .connection(getTabText)),
    "read_conversation": ControlVerb(["tabId": .int], .session(readConversation)),
    "send_text": ControlVerb(["tabId": .int, "text": .string], .session(sendText)),
    "send_key": ControlVerb(["tabId": .int, "key": .string], .session(sendKey)),
    "spawn": ControlVerb(
      ["workspaceId": .workspaceId, "cwd": .absolutePath, "command": .string, "select": .bool],
      .session(spawn)),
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
      ["workspaceId": .workspaceId], .session(activateWorkspace)),
    "prompt_agent": ControlVerb(
      ["tabId": .int, "text": .string, "timeoutMs": .int], .connection(promptAgent)),
    "wait_for_event": ControlVerb(
      ["tabId": .int, "kinds": .strings, "value": .string, "after": .int, "timeoutMs": .int],
      .connection(waitForEvent)),
    "watch_state": ControlVerb(.connection(watchState)),
    "get_request": ControlVerb(["requestId": .string], .session(getRequest)),
    "await_request_answer": ControlVerb(
      ["requestId": .string, "input": .any, "currentText": .string],
      .connection(awaitRequestAnswer)),
    "session_log": ControlVerb(
      ["since": .string, "until": .string, "limit": .int, "sessionId": .string],
      .connection(sessionLog)),
    "restore_sessions": ControlVerb(["sessionIds": .strings], .session(restoreSessions)),
    "focus_tab": ControlVerb(["tabId": .int], .session(focusTab)),
    "close_tab": ControlVerb(["tabId": .int], .session(closeTab)),
    "open_file": ControlVerb(["tabId": .int, "path": .string], .screen(openFile)),
    "open_diff": ControlVerb(
      ["tabId": .int, "path": .string, "kind": .string], .screen(openDiff)),
    "config_list": ControlVerb(["workspaceId": .workspaceId], .session(configList)),
    "config_set": ControlVerb(
      ["key": .string, "value": .any, "scope": .string, "workspaceId": .workspaceId],
      .session(configSet)),
    "create_workspace": ControlVerb(
      ["name": .string, "rootPath": .absolutePath], .session(createWorkspace)),
    "rename_workspace": ControlVerb(
      ["workspaceId": .workspaceId, "name": .string], .session(renameWorkspace)),
    "set_workspace_root": ControlVerb(
      ["workspaceId": .workspaceId, "rootPath": .absolutePath], .session(setWorkspaceRoot)),
    "remove_workspace": ControlVerb(["workspaceId": .workspaceId], .session(removeWorkspace)),
    "quit_for_update": ControlVerb(.connection(quitForUpdate)),
    "completion_update": ControlVerb(
      ["tabId": .int, "buffer": .string, "cursor": .int], .silent(completionUpdate)),
    "completion_end": ControlVerb(["tabId": .int], .silent(completionEnd)),
    "completion_accept": ControlVerb(
      ["tabId": .int, "advance": .bool], .screen(completionAccept)),
    "harness_status": ControlVerb(
      ["workspaceId": .workspaceId, "dir": .absolutePath], .session(harnessStatus)),
    "harness_plugin_list": ControlVerb(
      ["workspaceId": .workspaceId, "dir": .absolutePath], .session(harnessPluginList)),
    "harness_plugin_set": ControlVerb(
      [
        "plugin": .string, "enabled": .clearable(.bool), "scope": .string,
        "workspaceId": .workspaceId,
      ], .session(harnessPluginSet)),
    "harness_agent_list": ControlVerb(
      ["workspaceId": .workspaceId, "dir": .absolutePath], .session(harnessAgentList)),
    "harness_priority_list": ControlVerb(.session(harnessPriorityList)),
    "harness_priority_set": ControlVerb(
      ["chain": .clearable(.objects)], .session(harnessPrioritySet)),
    "harness_priority_note_set": ControlVerb(
      ["cli": .string, "model": .string, "note": .clearable(.string)],
      .session(harnessPriorityNoteSet)),
    "harness_trust_list": ControlVerb(.session(harnessTrustList)),
    "harness_trust_revoke": ControlVerb(
      ["path": .absolutePath, "kind": .string], .session(harnessTrustRevoke)),
  ]
}
