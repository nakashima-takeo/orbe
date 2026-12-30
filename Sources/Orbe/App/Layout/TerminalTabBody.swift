import AppKit
import OrbeSessionLog
import OrbeTerminalWire

final class TerminalTabBody {
  private(set) var tabId: Int
  // この番号のシェルが、端末ホストで動いているかもしれない。
  var mayHaveShell = false
  let openedByJob: Bool
  private(set) var terminal: any TabTerminal
  private(set) var face: SurfaceScrollView?
  private var unshownFace: SurfaceScrollView?
  var surfaceView: SurfaceView? { face?.surfaceView }

  var onTitleChange: (() -> Void)?
  var onEndedTitleChange: (() -> Void)?
  var onPwdChange: (() -> Void)?
  var onWindowCommand: ((WindowCommand) -> Void)?
  var onCloseRequest: (() -> Void)?
  var onAgentStateChange: (() -> Void)?
  var onAgentNeedsAttention: (() -> Void)?
  var onHookReport: (() -> Void)?
  var onIdentityTransition: ((WorkspaceTab.IdentityTransition, _ date: Date) -> Void)?

  private(set) var launch: TerminalLaunch
  private(set) var title = ""
  private var reportedCwd: String?
  var cwd: String { reportedCwd ?? launch.cwd }

  private(set) var sessionTitle: String?
  // 端末ホストは、消したタイトルを持ち続け、Orbe を開き直したときの一覧に載せる。
  private(set) var endedTitle: String? {
    didSet { if endedTitle != oldValue { onEndedTitleChange?() } }
  }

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
      if case .launchFailed = terminal.status { endAgent() }
    }
  }

  // シェルが無いのに、タブが残る。
  private func endAgent() {
    let hadState = agentState != nil
    recordDetached(origin: .process)
    if agentSlot != .none { clearSessionTitles() }
    agentSlot = .none
    // 起動の呼び出しの中で失敗したときも、呼び出した側が待ち始めた後に届ける。
    if !hadState { DispatchQueue.main.async { [weak self] in self?.emitAgentState() } }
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

  func renumber(_ id: Int, with replacement: any TabTerminal) -> any TabTerminal {
    tabId = id
    mayHaveShell = false
    return replaceTerminal(with: replacement)
  }

  private func replaceTerminal(with replacement: any TabTerminal) -> any TabTerminal {
    let replaced = terminal
    replaced.onEvent = nil
    replaced.onStatusChange = nil
    terminal = replacement
    wireTerminal()
    (face, unshownFace) = (nil, nil)
    return replaced
  }

  func returnToDormant(with replacement: any TabTerminal) -> any TabTerminal {
    let ended = replaceTerminal(with: replacement)
    launch = TerminalLaunch(cwd: cwd)
    reportedCwd = nil
    title = ""
    endedTitle = nil
    let hadState = agentState != nil
    if let session = agentSlot.session, session.sessionId != nil {
      agentSlot = .dormant(session)
    } else {
      agentSlot = .none
    }
    if !hadState { emitAgentState() }
    onTitleChange?()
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
      endedTitle = nil
      guard reported != title else { return }
      title = reported
      onTitleChange?()
    case .pwd(let reported):
      // 空は「分からない」を表す。
      guard !reported.isEmpty, reported != reportedCwd else { return }
      // 端末ホストは、プログラムがタイトルを付けるまで、作業フォルダーのパスをタイトルとして知らせる。
      if title == cwd { title = "" }
      reportedCwd = reported
      ControlServer.shared.emit(.pwd(tabId: tabId, path: reported))
      onPwdChange?()
    case .agentReports(let reports):
      applyReports(reports)
    case .closeRequested:
      onCloseRequest?()
    case .exitedStayingOpen:
      endAgent()
    }
  }

  func materialize() {
    mayHaveShell = true
    if case .dormant(let session) = agentSlot {
      let identity = agentSlot.identity
      if let spawn = resumeSpawn?(session) {
        launch.command = spawn.command
        launch.env = spawn.env
        agentSlot = .live(session: session, report: nil)
        if let identity { onIdentityTransition?(.opened(identity), Date()) }
      } else {
        agentSlot = .none
        if let identity {
          onIdentityTransition?(.closed(identity, origin: .unresolved, reason: nil), Date())
        }
        clearSessionTitles()
      }
    }
    OrbeRuntimeEnv.inject(into: &launch.env, tabId: tabId)
    terminal.start(launch)
  }

  func reconnect(to running: RunningTerminal, keptAs kept: KeptTab) {
    mayHaveShell = true
    if agentSlot.identity != kept.agentSlot.identity { sessionTitle = nil }
    endedTitle = running.title == kept.endedTitle ? kept.endedTitle : nil
    title = endedTitle == nil ? running.title ?? "" : ""
    agentSlot = kept.agentSlot
    receive(.pwd(running.workingDirectory))
    onTitleChange?()
    terminal.reconnect(to: running)
  }

  // 途中の状態を 1 つずつ入れると、開き直した直後に、過ぎた状態の通知とイベントが続けて出る。
  func applyReports(_ reports: [TerminalReport], receivedAt: Date = Date()) {
    var slot = agentSlot
    var hasChangedState = false
    var hasHook = false
    var changes: [SessionChange] = []
    for report in reports {
      let before = slot
      guard let applied = slot.apply(report, receivedAt: receivedAt) else { continue }
      if applied.hasChangedState { hasChangedState = true }
      if case .hook = report { hasHook = true }
      if before.session != slot.session {
        changes.append(SessionChange(before: before, after: slot, applied: applied))
      }
    }
    // agentSlot を変えると、端末ホストに預ける。その後に落ちると、もう一度届いた報告では同一性が変わらず、記録が欠ける。
    for change in changes { record(change) }
    agentSlot = slot
    if hasHook { onHookReport?() }
    if hasChangedState, agentState == "waiting" || agentState == "done" {
      onAgentNeedsAttention?()
    }
  }

  private func record(_ change: SessionChange) {
    let (before, after, applied) = (change.before, change.after, change.applied)
    let hasNewIdentity = before.identity != after.identity
    if hasNewIdentity, let closed = before.identity {
      onIdentityTransition?(.closed(closed, origin: .agent, reason: applied.reason), applied.date)
    }
    if change.endsSession { clearSessionTitles() }
    if hasNewIdentity, let opened = after.identity {
      onIdentityTransition?(.opened(opened), applied.date)
    }
  }

  func applySessionTitle(_ lookup: SessionTitleLookup, for identity: SessionEvent.Agent) {
    guard agentSlot.identity == identity else { return }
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
    guard sessionTitle != nil || !title.isEmpty else { return }
    sessionTitle = nil
    if !title.isEmpty { endedTitle = title }
    title = ""
    onTitleChange?()
  }

  func recordDetached(origin: TabCloseOrigin) {
    guard let identity = agentSlot.identity else { return }
    onIdentityTransition?(
      .closed(identity, origin: origin.sessionLogOrigin, reason: nil), Date())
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

  func tabState(explicitTitle: String?) -> TabState {
    .terminal(
      cwd: cwd,
      agent: agentSlot.session.flatMap { $0.sessionId != nil ? $0 : nil },
      openedByJob: openedByJob,
      explicitTitle: explicitTitle,
      id: tabId)
  }
}

private struct SessionChange {
  let before: AgentSlot
  let after: AgentSlot
  let applied: AgentSlot.Applied

  // 会話の ID が後から分かっただけなら、同じ会話が続いている。
  var endsSession: Bool {
    guard let old = before.session else { return false }
    guard let new = after.session else { return true }
    return old.command != new.command || old.sessionId.map { $0 != new.sessionId } ?? false
  }
}
