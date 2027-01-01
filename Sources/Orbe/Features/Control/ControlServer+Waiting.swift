import Foundation

struct AgentLaunch {
  let tabId: Int
  let workspaceId: UUID
  let command: String
  let agent: ResolvedAgent?
  var readyAsOpened: Bool?
  var startedWithInput = false

  init(
    tabId: Int, workspaceId: UUID, agent: ResolvedAgent,
    readyAsOpened: Bool? = nil, startedWithInput: Bool = false
  ) {
    self.tabId = tabId
    self.workspaceId = workspaceId
    self.command = agent.command
    self.agent = agent
    self.readyAsOpened = readyAsOpened
    self.startedWithInput = startedWithInput
  }

  init(
    tabId: Int, workspaceId: UUID, command: String, agent: ResolvedAgent?,
    readyAsOpened: Bool? = nil, startedWithInput: Bool = false
  ) {
    self.tabId = tabId
    self.workspaceId = workspaceId
    self.command = command
    self.agent = agent
    self.readyAsOpened = readyAsOpened
    self.startedWithInput = startedWithInput
  }

  func toDict(ready: Bool) -> [String: Any] {
    let agentDict: [String: Any] = agent?.controlDict ?? ["command": command, "path": NSNull()]
    return [
      "tabId": tabId, "workspaceId": workspaceId.uuidString,
      "agent": agentDict,
      "ready": ready && !startedWithInput,
    ]
  }
}

extension ControlServer {
  func waitForEvent(id: Any?, params p: ControlParams, conn: Connection) {
    let purpose: WaitPurpose
    let after: Int?
    let timeoutMs: Int
    do throws(ControlError) {
      let tabId = try p.optionalInt("tabId")
      let kinds = try p.optionalStrings("kinds")
      let value = try p.optionalString("value")
      after = try p.optionalInt("after")
      timeoutMs = try WaitTimeout.parse(p, default: WaitTimeout.eventDefaultMs)
      purpose = try WaitPurpose.eventFilter(tabId: tabId, kinds: kinds, value: value)
      if let after, after < 0 { throw p.invalid("after") }
    } catch {
      return conn.respond(id: id, result: .failure(error))
    }
    conn.waitForEvent(id: id, purpose: purpose, after: after, timeoutMs: timeoutMs)
  }

  func promptAgent(id: Any?, params p: ControlParams, conn: Connection) {
    let tabId: Int
    let text: String
    let timeoutMs: Int
    do throws(ControlError) {
      tabId = try p.int("tabId")
      text = try p.string("text")
      timeoutMs = try WaitTimeout.parse(p, default: WaitTimeout.promptDefaultMs)
    } catch {
      return conn.respond(id: id, result: .failure(error))
    }
    let peer = conn.peer
    DispatchQueue.main.async {
      let sent = Result { () throws(ControlError) in
        let target = try self.requireTarget(for: peer)
        guard let tab = target.controlResolveTab(tabId) else {
          throw ControlError(code: -32004, message: "tab not found")
        }
        guard let terminal = tab.terminalBody else { throw Self.notATerminalTab }
        if let refusal = target.controlPromptAgent(tab: tab, terminal: terminal, text: text) {
          throw refusal
        }
      }
      self.queue.async {
        switch sent {
        case .failure(let refusal):
          conn.respond(id: id, result: .failure(refusal))
        case .success:
          conn.arm(id: id, purpose: .promptOutcome(tabId: tabId), timeoutMs: timeoutMs)
        }
      }
    }
  }

  func launchAgent(
    id: Any?, conn: Connection, timeoutMs: Int,
    launch: @escaping (ControlTarget) -> Result<AgentLaunch, ControlError>
  ) {
    let peer = conn.peer
    DispatchQueue.main.async {
      let outcome = Result { () throws(ControlError) in
        launch(try self.requireTarget(for: peer))
      }.flatMap { $0 }
      self.queue.async {
        switch outcome {
        case .failure(let error):
          conn.respond(id: id, result: .failure(error))
        case .success(let launched) where launched.readyAsOpened != nil:
          conn.respond(id: id, result: .success(launched.toDict(ready: launched.readyAsOpened!)))
        case .success(let launched) where AgentCatalog.reportsIdleOnStart(launched.command):
          conn.arm(
            id: id, purpose: .agentReady(tabId: launched.tabId, launch: launched),
            timeoutMs: timeoutMs)
        case .success(let launched):
          conn.respond(id: id, result: .success(launched.toDict(ready: false)))
        }
      }
    }
  }
}
