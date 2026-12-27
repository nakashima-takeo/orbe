import AppKit
import OrbeSessionLog

final class TerminalTabBody {
  let tabId: Int
  let openedByJob: Bool
  let terminal: SurfaceScrollView
  var surface: SurfaceView { terminal.surfaceView }

  var onPwdChange: (() -> Void)?
  var onAgentStateChange: (() -> Void)?
  var onIdentityTransition: ((WorkspaceTab.IdentityTransition) -> Void)?

  private(set) var agentSlot: AgentSlot = .none {
    didSet {
      if agentState != oldValue.report?.state {
        ControlServer.shared.emit(
          .agentState(
            tabId: tabId, state: agentState, message: agentReport?.message?.text,
            sessionId: agentSlot.session?.sessionId))
      }
      if agentSlot != oldValue { onAgentStateChange?() }
    }
  }

  var agentReport: AgentReport? { agentSlot.report }
  var agentState: String? { agentReport?.state }
  var isDormant: Bool { agentSlot.isDormant }
  var cwd: String { surface.currentPwd ?? surface.initialCwd }

  private let resumeSpawn: WorkspaceTab.ResumeSpawn?

  init(
    tabId: Int, cwd: String, command: String? = nil, env: [String: String] = [:], openedByJob: Bool
  ) {
    self.tabId = tabId
    self.openedByJob = openedByJob
    resumeSpawn = nil
    terminal = SurfaceScrollView(surfaceView: SurfaceView(frame: .zero, cwd: cwd))
    surface.initialCommand = command
    surface.initialEnv = env
  }

  init(
    tabId: Int, cwd: String, agent: AgentSession?, openedByJob: Bool,
    resumeSpawn: @escaping WorkspaceTab.ResumeSpawn
  ) {
    self.tabId = tabId
    self.openedByJob = openedByJob
    self.resumeSpawn = resumeSpawn
    terminal = SurfaceScrollView(surfaceView: SurfaceView(frame: .zero, cwd: cwd))
    if let agent, agent.sessionId != nil { agentSlot = .dormant(agent) }
  }

  func materialize() {
    if case .dormant(let session) = agentSlot {
      let identity = identity(of: agentSlot)
      if let spawn = resumeSpawn?(session) {
        surface.initialCommand = spawn.command
        surface.initialEnv = spawn.env
        agentSlot = .live(session: session, report: nil)
        if let identity { onIdentityTransition?(.opened(identity)) }
      } else {
        agentSlot = .none
        if let identity {
          onIdentityTransition?(.closed(identity, origin: .unresolved, reason: nil))
        }
      }
    }
    OrbeRuntimeEnv.inject(into: &surface.initialEnv, tabId: tabId)
  }

  @discardableResult
  func applyReport(_ report: AgentHookReport, now: Date = Date()) -> Bool {
    let before = identity(of: agentSlot)
    var changed = false
    switch agentSlot {
    case .dormant:
      break
    case .live where report.state == "clear":
      agentSlot = .none
      changed = true
    case .none where report.state == "clear":
      break
    case .none, .live:
      let session =
        agentSlot.session?.updated(command: report.agent, sessionId: report.sessionId)
        ?? AgentSession(command: report.agent, sessionId: report.sessionId)
      if let prior = agentReport, prior.state == report.state {
        let keep = report.message?.source != "tool" && prior.message?.source == "tool"
        agentSlot = .live(
          session: session,
          report: AgentReport(
            state: report.state, message: keep ? prior.message : report.message,
            stateChangedAt: prior.stateChangedAt))
      } else {
        agentSlot = .live(
          session: session,
          report: AgentReport(state: report.state, message: report.message, stateChangedAt: now))
        changed = true
      }
    }
    let after = identity(of: agentSlot)
    if let before, before != after {
      onIdentityTransition?(.closed(before, origin: .agent, reason: report.reason))
    }
    if let after, before != after { onIdentityTransition?(.opened(after)) }
    return changed
  }

  func recordDetached(origin: TabCloseOrigin) {
    guard let identity = identity(of: agentSlot) else { return }
    onIdentityTransition?(.closed(identity, origin: origin.sessionLogOrigin, reason: nil))
  }

  func settleReport(toIdleWhere shouldSettle: (String) -> Bool) {
    guard case .live(let session, .some(var report)) = agentSlot, shouldSettle(report.state)
    else { return }
    report.state = "idle"
    agentSlot = .live(session: session, report: report)
  }

  func pwdChanged() {
    ControlServer.shared.emit(.pwd(tabId: tabId, path: surface.currentPwd))
    onPwdChange?()
  }

  func tabState(explicitTitle: String?) -> TabState {
    .terminal(
      cwd: cwd,
      agent: agentSlot.session.flatMap { $0.sessionId != nil ? $0 : nil },
      openedByJob: openedByJob, explicitTitle: explicitTitle)
  }

  private func identity(of slot: AgentSlot) -> SessionEvent.Agent? {
    guard let session = slot.session, let sessionId = session.sessionId else { return nil }
    return SessionEvent.Agent(command: session.command, sessionId: sessionId)
  }
}
