import AppKit
import OrbeSessionLog

final class TerminalTabBody {
  let tabId: Int
  let openedByJob: Bool
  let terminal: SurfaceScrollView
  var surface: SurfaceView { terminal.surfaceView }

  var onTitleChange: (() -> Void)?
  var onPwdChange: (() -> Void)?
  var onAgentStateChange: (() -> Void)?
  var onAgentNeedsAttention: (() -> Void)?
  var onIdentityTransition: ((WorkspaceTab.IdentityTransition) -> Void)?

  private(set) var sessionTitle: String?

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
  var sessionIdentity: SessionEvent.Agent? { identity(of: agentSlot) }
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
        clearSessionTitles()
      }
    }
    OrbeRuntimeEnv.inject(into: &surface.initialEnv, tabId: tabId)
  }

  func applyReport(_ report: AgentHookReport, now: Date = Date()) {
    let oldSession = agentSlot.session
    let before = identity(of: agentSlot)
    let hasChangedState = agentSlot.apply(report, at: now)
    let after = identity(of: agentSlot)
    if let before, before != after {
      onIdentityTransition?(.closed(before, origin: .agent, reason: report.reason))
    }
    if Self.didSwitchOrEndSession(from: oldSession, to: agentSlot.session) {
      clearSessionTitles()
    }
    if let after, before != after { onIdentityTransition?(.opened(after)) }
    if hasChangedState { requestAttentionIfNeeded() }
  }

  private static func didSwitchOrEndSession(
    from oldSession: AgentSession?, to newSession: AgentSession?
  ) -> Bool {
    guard let oldSession else { return false }
    guard let newSession else { return true }
    if oldSession.command != newSession.command { return true }
    if let oldId = oldSession.sessionId, oldId != newSession.sessionId { return true }
    return false
  }

  func applySessionTitle(_ lookup: SessionTitleLookup, for identity: SessionEvent.Agent) {
    guard sessionIdentity == identity else { return }
    let next: String?
    switch lookup {
    case .found(let title): next = TextSanitizer.sanitizeOptionalTitle(title)
    case .absent: next = nil
    case .unavailable: return
    }
    guard sessionTitle != next else { return }
    sessionTitle = next
    onTitleChange?()
  }

  private func clearSessionTitles() {
    guard sessionTitle != nil || !surface.title.isEmpty else { return }
    sessionTitle = nil
    surface.clearTitleSilently()
    onTitleChange?()
  }

  func applyProgramStatus(_ status: ProgramStatus, now: Date = Date()) {
    if agentSlot.apply(status, at: now) { requestAttentionIfNeeded() }
  }

  private func requestAttentionIfNeeded() {
    if agentState == "waiting" || agentState == "done" { onAgentNeedsAttention?() }
  }

  func recordDetached(origin: TabCloseOrigin) {
    guard let identity = identity(of: agentSlot) else { return }
    onIdentityTransition?(.closed(identity, origin: origin.sessionLogOrigin, reason: nil))
  }

  func consumeDoneState() {
    guard agentState == "done" else { return }
    updateReport { $0.state = "idle" }
  }

  func resetAgentState() {
    guard let agentState, AgentRollup.priorityOrder.contains(agentState) else { return }
    updateReport {
      $0.state = "idle"
      $0.notifiedWait = .none
    }
  }

  private func updateReport(_ update: (inout AgentReport) -> Void) {
    guard case .live(let session, .some(var report)) = agentSlot else { return }
    update(&report)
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
