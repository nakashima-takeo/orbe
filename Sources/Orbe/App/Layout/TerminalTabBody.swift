import AppKit
import OrbeSessionLog
import OrbeTerminalWire

final class TerminalTabBody {
  let tabId: Int
  let openedByJob: Bool
  private(set) var terminal: any TabTerminal
  private(set) var face: SurfaceScrollView?
  private var unshownFace: SurfaceScrollView?
  var surfaceView: SurfaceView? { face?.surfaceView }

  var onTitleChange: (() -> Void)?
  var onPwdChange: (() -> Void)?
  var onWindowCommand: ((WindowCommand) -> Void)?
  var onCloseRequest: (() -> Void)?
  var onAgentStateChange: (() -> Void)?
  var onIdentityTransition: ((WorkspaceTab.IdentityTransition) -> Void)?

  private(set) var launch: TerminalLaunch
  private(set) var title = ""
  private(set) var reportedCwd: String?
  var cwd: String { reportedCwd ?? launch.cwd }

  private(set) var agentSlot: AgentSlot = .none {
    didSet {
      if agentState != oldValue.report?.state { emitAgentState() }
      if agentSlot != oldValue { onAgentStateChange?() }
    }
  }

  var agentReport: AgentReport? { agentSlot.report }
  var agentState: String? { agentReport?.state }
  var isDormant: Bool { agentSlot.isDormant }

  private let resumeSpawn: WorkspaceTab.ResumeSpawn?

  init(
    tabId: Int, terminal: any TabTerminal, launch: TerminalLaunch, agent: AgentSession? = nil,
    openedByJob: Bool, resumeSpawn: WorkspaceTab.ResumeSpawn? = nil
  ) {
    self.tabId = tabId
    self.openedByJob = openedByJob
    self.terminal = terminal
    self.launch = launch
    self.resumeSpawn = resumeSpawn
    if let agent, agent.sessionId != nil { agentSlot = .dormant(agent) }
    wireTerminal()
  }

  private func wireTerminal() {
    terminal.onEvent = { [weak self] event in self?.receive(event) }
    terminal.onStatusChange = { [weak self] in
      guard let self else { return }
      face?.show(terminal.status)
    }
  }

  func makeFace() {
    guard face == nil else { return }
    face = unshownFace ?? newFace()
    unshownFace = nil
    face?.show(terminal.status)
  }

  private func newFace() -> SurfaceScrollView {
    let surfaceView = SurfaceView(frame: .zero, terminal: terminal)
    surfaceView.onWindowCommand = { [weak self] command in self?.onWindowCommand?(command) }
    let face = SurfaceScrollView(surfaceView: surfaceView)
    face.onRecover = { [weak self] in self?.terminal.recover() }
    return face
  }

  func paste(_ text: String) {
    prepareForInput()
    terminal.paste(text)
  }

  func press(_ key: SurfaceKeyInput) {
    prepareForInput()
    terminal.press(key)
  }

  private func prepareForInput() {
    guard terminal.acceptsInput, face == nil, unshownFace == nil else { return }
    let face = newFace()
    face.surfaceView.attachSurface()
    unshownFace = face
  }

  func returnToDormant(with replacement: any TabTerminal) -> any TabTerminal {
    let ended = terminal
    ended.onEvent = nil
    ended.onStatusChange = nil
    terminal = replacement
    wireTerminal()
    (face, unshownFace) = (nil, nil)
    launch = TerminalLaunch(cwd: cwd)
    reportedCwd = nil
    title = ""
    let hadState = agentState != nil
    if let session = agentSlot.session, session.sessionId != nil {
      agentSlot = .dormant(session)
    } else {
      agentSlot = .none
    }
    if !hadState { emitAgentState() }
    return ended
  }

  private func emitAgentState() {
    ControlServer.shared.emit(
      .agentState(
        tabId: tabId, state: agentState, message: agentReport?.message?.text,
        sessionId: agentSlot.session?.sessionId))
  }

  private func receive(_ event: TerminalEvent) {
    switch event {
    case .title(let reported):
      guard reported != title else { return }
      title = reported
      onTitleChange?()
    case .pwd(let reported):
      // 空は「分からない」を表す。
      guard !reported.isEmpty, reported != reportedCwd else { return }
      reportedCwd = reported
      ControlServer.shared.emit(.pwd(tabId: tabId, path: reported))
      onPwdChange?()
    case .closeRequested:
      onCloseRequest?()
    }
  }

  func materialize() {
    if case .dormant(let session) = agentSlot {
      let identity = identity(of: agentSlot)
      if let spawn = resumeSpawn?(session) {
        launch.command = spawn.command
        launch.env = spawn.env
        agentSlot = .live(session: session, report: nil)
        if let identity { onIdentityTransition?(.opened(identity)) }
      } else {
        agentSlot = .none
        if let identity {
          onIdentityTransition?(.closed(identity, origin: .unresolved, reason: nil))
        }
      }
    }
    OrbeRuntimeEnv.inject(into: &launch.env, tabId: tabId)
    terminal.start(launch)
  }

  func reconnect(to running: RunningTerminal, agent: AgentSlot) {
    agentSlot = agent
    receive(.title(running.title ?? ""))
    receive(.pwd(running.workingDirectory))
    terminal.reconnect(to: running)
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

  func tabState(explicitTitle: String?) -> TabState {
    .terminal(
      cwd: cwd,
      agent: agentSlot.session.flatMap { $0.sessionId != nil ? $0 : nil },
      openedByJob: openedByJob,
      explicitTitle: explicitTitle,
      id: tabId)
  }

  private func identity(of slot: AgentSlot) -> SessionEvent.Agent? {
    guard let session = slot.session, let sessionId = session.sessionId else { return nil }
    return SessionEvent.Agent(command: session.command, sessionId: sessionId)
  }
}
