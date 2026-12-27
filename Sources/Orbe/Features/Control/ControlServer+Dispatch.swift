import Foundation
import OrbeSessionLog

extension ControlServer {
  private static let tabNotFound = ControlError(code: -32004, message: "tab not found")

  func getTabText(id: Any?, params p: ControlParams, conn: Connection) {
    DispatchQueue.main.async {
      let respond = { (result: Result<Any, ControlError>) in
        self.queue.async { conn.respond(id: id, result: result) }
      }
      let request = self.onWindow { target in
        Result { () throws(ControlError) in try Self.tabTextRequest(target, p) }.flatMap { $0 }
      }
      switch request {
      case .failure(let error):
        respond(.failure(error))
      case .success(let (terminal, scrollback)):
        terminal.readText(scrollback: scrollback) { respond(.success(["text": $0])) }
      }
    }
  }

  private static func tabTextRequest(_ target: ControlTarget, _ p: ControlParams)
    throws(ControlError) -> Result<(terminal: any TabTerminal, scrollback: Bool), ControlError>
  {
    let tabId = try p.optionalInt("tabId")
    let scrollback = try p.optionalBool("scrollback") ?? false
    guard let tab = tabId.flatMap(target.controlResolveTab) else { return .failure(tabNotFound) }
    guard let body = tab.terminalBody else { return .failure(notATerminalTab) }
    return .success((body.terminal, scrollback))
  }

  static func sendText(_ target: ControlTarget, _ p: ControlParams) throws(ControlError)
    -> Result<Any, ControlError>
  {
    let tabId = try p.optionalInt("tabId")
    let text = try p.optionalString("text")
    guard let tab = tabId.flatMap(target.controlResolveTab) else { return .failure(tabNotFound) }
    guard let text else { throw p.missing("text") }
    guard let terminal = tab.terminalBody?.terminal else { return .failure(notATerminalTab) }
    terminal.paste(text)
    return .success(["ok": true])
  }

  static func sendKey(_ target: ControlTarget, _ p: ControlParams) throws(ControlError)
    -> Result<Any, ControlError>
  {
    let tabId = try p.optionalInt("tabId")
    let spec = try p.optionalString("key")
    guard let tab = tabId.flatMap(target.controlResolveTab) else { return .failure(tabNotFound) }
    guard let key = spec.flatMap(ControlKey.parse) else { throw p.invalid("key") }
    guard let terminal = tab.terminalBody?.terminal else { return .failure(notATerminalTab) }
    terminal.press(key)
    return .success(["ok": true])
  }

  static func focusTab(_ target: ControlTarget, _ p: ControlParams) throws(ControlError)
    -> Result<Any, ControlError>
  {
    target.controlFocusTab(tabId: try p.int("tabId"))
  }

  static func closeTab(_ target: ControlTarget, _ p: ControlParams) throws(ControlError)
    -> Result<Any, ControlError>
  {
    target.controlCloseTab(tabId: try p.int("tabId"))
  }

  static func openFile(_ target: ControlTarget, _ p: ControlParams) throws(ControlError)
    -> Result<Any, ControlError>
  {
    let tabId = try p.int("tabId")
    guard let path = try p.optionalString("path"), !path.isEmpty else { throw p.missing("path") }
    return target.controlOpenFile(tabId: tabId, path: path)
  }

  private static let openDiffKinds: [EditorDiff.Kind] = [.workingTree, .staged]

  private static func controlName(of kind: EditorDiff.Kind) -> String? {
    switch kind {
    case .workingTree: "workingTree"
    case .staged: "staged"
    case .allChanges, .pullRequest, .commit: nil
    }
  }

  static func openDiff(_ target: ControlTarget, _ p: ControlParams) throws(ControlError)
    -> Result<Any, ControlError>
  {
    let tabId = try p.int("tabId")
    let path = try p.optionalString("path")
    let kind = try p.string("kind")
    guard let path, !path.isEmpty else { throw p.missing("path") }
    guard !path.utf8.contains(0) else { throw p.invalid("path", "must not contain NUL") }
    guard let diffKind = openDiffKinds.first(where: { controlName(of: $0) == kind }) else {
      throw p.invalid("kind", "pass workingTree or staged")
    }
    return target.controlOpenDiff(tabId: tabId, path: path, kind: diffKind)
  }

  static func reportAgent(_ target: ControlTarget, _ p: ControlParams) throws(ControlError)
    -> Result<Any, ControlError>
  {
    let tabId = try p.optionalInt("tabId")
    let report = try hookReport(p)
    guard let tab = tabId.flatMap(target.controlResolveTab) else { return .failure(tabNotFound) }
    guard let report else {
      return .failure(ControlError(code: -32602, message: "missing agent/state"))
    }
    if let sessionId = report.sessionId, !AgentSessionId.isSafe(sessionId) {
      throw p.invalid("sessionId")
    }
    guard let terminal = tab.terminalBody else { return .failure(notATerminalTab) }
    target.controlReportAgent(tab: tab, terminal: terminal, report: report)
    return .success(["ok": true])
  }

  private static func hookReport(_ p: ControlParams) throws(ControlError) -> AgentHookReport? {
    let agent = try p.optionalString("agent")
    let state = try p.optionalString("state")
    let sessionId = try p.optionalString("sessionId")
    let message = try p.optionalString("message")
    let source = try p.optionalString("messageSource")
    let reason = try p.optionalString("reason")
    guard let agent, let state else { return nil }
    return AgentHookReport(
      agent: agent, state: state, sessionId: sessionId,
      message: message.map { AgentMessage(text: $0, source: source) }, reason: reason)
  }

  func spawnAgent(id: Any?, params p: ControlParams, conn: Connection) {
    let timeoutMs: Int
    let command: String?
    let workspaceId: UUID?
    let cwd: String?
    let prompt: String?
    do throws(ControlError) {
      command = try p.optionalString("command")
      workspaceId = try p.optionalWorkspaceId()
      cwd = try p.optionalAbsolutePath("cwd")
      prompt = try p.optionalString("prompt")
      timeoutMs = try WaitTimeout.parse(p, default: WaitTimeout.launchDefaultMs)
    } catch {
      return conn.respond(id: id, result: .failure(error))
    }
    launchAgent(id: id, conn: conn, timeoutMs: timeoutMs) {
      $0.controlSpawnAgent(
        command: command, workspaceId: workspaceId, cwd: cwd, prompt: prompt,
        openedByJob: p.fromJob)
    }
  }

  func resumeAgent(id: Any?, params p: ControlParams, conn: Connection) {
    let timeoutMs: Int
    let command: String
    let sessionId: String
    let workspaceId: UUID?
    let cwd: String?
    do throws(ControlError) {
      command = try p.string("command")
      sessionId = try p.string("sessionId")
      workspaceId = try p.optionalWorkspaceId()
      cwd = try p.optionalAbsolutePath("cwd")
      timeoutMs = try WaitTimeout.parse(p, default: WaitTimeout.launchDefaultMs)
      guard AgentSessionId.isSafe(sessionId) else { throw p.invalid("sessionId") }
    } catch {
      return conn.respond(id: id, result: .failure(error))
    }
    launchAgent(id: id, conn: conn, timeoutMs: timeoutMs) {
      $0.controlResumeAgent(
        command: command, sessionId: sessionId, workspaceId: workspaceId, cwd: cwd,
        openedByJob: p.fromJob)
    }
  }

  static func restoreSessions(_ target: ControlTarget, _ p: ControlParams) throws(ControlError)
    -> Result<Any, ControlError>
  {
    let ids = try p.strings("sessionIds")
    guard !ids.isEmpty, ids.count <= SessionLogLimits.restoreMaxIds,
      ids.allSatisfy(AgentSessionId.isSafe)
    else { throw p.invalid("sessionIds") }
    return target.controlRestoreSessions(sessionIds: ids, openedByJob: p.fromJob)
  }

  static func configList(_ target: ControlTarget, _ p: ControlParams) throws(ControlError)
    -> Result<Any, ControlError>
  {
    target.controlConfigList(workspaceId: try p.optionalWorkspaceId())
  }

  static func configSet(_ target: ControlTarget, _ p: ControlParams) throws(ControlError)
    -> Result<Any, ControlError>
  {
    let key = try p.string("key")
    let value = try p.value("value")
    let scope = try p.string("scope")
    return target.controlConfigSet(
      key: key, value: value, scope: scope, workspaceId: try p.optionalWorkspaceId())
  }

  static func createWorkspace(_ target: ControlTarget, _ p: ControlParams) throws(ControlError)
    -> Result<Any, ControlError>
  {
    let name = try p.string("name")
    return target.controlCreateWorkspace(
      name: name, rootPath: try p.optionalAbsolutePath("rootPath"), openedByJob: p.fromJob)
  }

  static func renameWorkspace(_ target: ControlTarget, _ p: ControlParams) throws(ControlError)
    -> Result<Any, ControlError>
  {
    let workspaceId = try p.workspaceId()
    return target.controlRenameWorkspace(workspaceId: workspaceId, name: try p.string("name"))
  }

  static func setWorkspaceRoot(_ target: ControlTarget, _ p: ControlParams) throws(ControlError)
    -> Result<Any, ControlError>
  {
    let workspaceId = try p.workspaceId()
    return target.controlSetWorkspaceRoot(
      workspaceId: workspaceId, rootPath: try p.absolutePath("rootPath"))
  }

  static func removeWorkspace(_ target: ControlTarget, _ p: ControlParams) throws(ControlError)
    -> Result<Any, ControlError>
  {
    target.controlRemoveWorkspace(workspaceId: try p.workspaceId())
  }
}
