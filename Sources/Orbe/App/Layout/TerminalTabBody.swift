import Foundation
import OrbeSessionLog
import OrbeTerminalWire

final class TerminalTabBody {
  private(set) var tabId: Int
  // この番号のシェルが、端末ホストで動いているかもしれない。
  var mayHaveShell = false
  let openedByJob: Bool
  private(set) var terminal: any TabTerminal

  var onEvent: ((TabEvent) -> Void)?

  private(set) var launch: TerminalLaunch
  private(set) var title = ""
  private var reportedCwd: String?
  var cwd: String { reportedCwd ?? launch.cwd }

  private(set) var sessionTitle: String?

  private(set) var agentSlot: AgentSlot = .none {
    didSet {
      if let identity = oldValue.identity { heldConversations.insert(identity) }
      if agentState != oldValue.report?.state { emitAgentState() }
      if agentSlot != oldValue { onEvent?(.agentChanged) }
    }
  }

  private(set) var agentRun: AgentRun?
  private(set) var raisedRequests = RaisedRequests()

  // 会話は、CLI が終わるか別の会話に替わると agentSlot から離れるが、記録はタブを閉じるまで残る。
  private var heldConversations: Set<SessionEvent.Agent> = []
  var conversations: Set<SessionEvent.Agent> {
    agentSlot.identity.map { heldConversations.union([$0]) } ?? heldConversations
  }

  var agentReport: AgentReport? { agentSlot.report }
  var agentStatus: TabAgentStatus? { agentReport.map(TabAgentStatus.init) }
  var agentState: String? { agentReport?.state }
  var isDormant: Bool { agentSlot.isDormant }
  private(set) var hasEndedShell = false

  private let resumeSpawn: WorkspaceTab.ResumeSpawn?
  var preparedResume: WorkspaceTab.ResumeCommand?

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
      onEvent?(.terminalStatusChanged)
      if case .launchFailed = terminal.status { endAgent() }
    }
  }

  // シェルが無いのに、タブが残る。
  private func endAgent() {
    hasEndedShell = true
    let hadState = agentState != nil
    recordDetached(origin: .process)
    clearSessionTitle()
    agentRun = nil
    agentSlot = .none
    endRequests(.agentEnded)
    // 起動の呼び出しの中で失敗したときも、呼び出した側が待ち始めた後に届ける。
    if !hadState { DispatchQueue.main.async { [weak self] in self?.emitAgentState() } }
  }

  func renumber(_ id: Int, with replacement: any TabTerminal) -> any TabTerminal {
    tabId = id
    mayHaveShell = false
    replacement.isAwaitingStart = terminal.isAwaitingStart
    return replaceTerminal(with: replacement)
  }

  private func replaceTerminal(with replacement: any TabTerminal) -> any TabTerminal {
    let replaced = terminal
    replaced.onEvent = nil
    replaced.onStatusChange = nil
    terminal = replacement
    wireTerminal()
    return replaced
  }

  func returnToDormant(with replacement: any TabTerminal) -> any TabTerminal {
    let ended = replaceTerminal(with: replacement)
    hasEndedShell = false
    launch = TerminalLaunch(cwd: cwd)
    reportedCwd = nil
    title = ""
    let hadState = agentState != nil
    agentRun = nil
    if let session = agentSlot.session, session.sessionId != nil {
      agentSlot = .dormant(session)
    } else {
      agentSlot = .none
    }
    if !hadState { emitAgentState() }
    endRequests(.agentEnded)
    onEvent?(.titleChanged)
    return ended
  }

  private func emitAgentState() {
    onEvent?(.agentState(agentStatus, sessionId: agentSlot.session?.sessionId))
  }

  private func receive(_ event: TerminalEvent) {
    switch event {
    case .title(let reported):
      guard reported != title else { return }
      title = reported
      onEvent?(.titleChanged)
    case .pwd(let reported):
      // 空は「分からない」を表す。
      guard !reported.isEmpty, reported != reportedCwd else { return }
      // 端末ホストは、プログラムがタイトルを付けるまで、作業フォルダーのパスをタイトルとして知らせる。
      if title == cwd { title = "" }
      reportedCwd = reported
      onEvent?(.pwd(reported))
    case .agentReports(let reports):
      applyReports(reports)
    case .closeRequested:
      onEvent?(.closeRequested)
    case .exitedStayingOpen:
      endAgent()
    }
  }

  func materialize() {
    mayHaveShell = true
    hasEndedShell = false
    if case .dormant(let session) = agentSlot {
      let identity = agentSlot.identity
      let prepared = preparedResume
      preparedResume = nil
      if let spawn = prepared ?? resumeSpawn?(session) {
        launch.command = spawn.command
        launch.env = spawn.env
        agentSlot = .live(session: session, report: nil)
        if let identity { onEvent?(.identity(.opened(identity), at: Date())) }
      } else {
        agentSlot = .none
        if let identity {
          onEvent?(
            .identity(.closed(identity, origin: .unresolved, reason: nil), at: Date()))
        }
        clearSessionTitle()
      }
    }
    OrbeRuntimeEnv.inject(into: &launch.env, tabId: tabId)
    terminal.start(launch)
  }

  func reconnect(to running: RunningTerminal, keptAs kept: KeptTab) {
    mayHaveShell = true
    if agentSlot.identity != kept.agentSlot.identity { sessionTitle = nil }
    title = running.title ?? ""
    agentRun = kept.run
    raisedRequests = kept.requests
    agentSlot = kept.agentSlot
    receive(.pwd(running.workingDirectory))
    onEvent?(.titleChanged)
    terminal.reconnect(to: running)
  }

  // 途中の状態を 1 つずつ入れると、開き直した直後に、過ぎた状態の通知とイベントが続けて出る。
  func applyReports(_ reports: [TerminalReport], receivedAt: Date = Date()) {
    var slot = agentSlot
    var run = agentRun
    var requests = raisedRequests
    var endedRequests: [RaisedRequests.Ended] = []
    var hasChangedState = false
    var hasHook = false
    var changes: [AgentSlotChange] = []
    var exchanges: [ExchangeReport] = []
    for report in reports {
      let before = slot
      endedRequests += requests.apply(report, during: run, receivedAt: receivedAt)
      guard let applied = slot.apply(report, run: &run, receivedAt: receivedAt) else { continue }
      if applied.hasChangedState { hasChangedState = true }
      if case .hook = report { hasHook = true }
      if let exchange = applied.exchange { exchanges.append(exchange) }
      if before.identity != slot.identity {
        changes.append(AgentSlotChange(before: before, after: slot, applied: applied))
      }
    }
    // agentSlot を変えると、端末ホストに預ける。その後に落ちると、もう一度届いた報告では同一性が変わらず、記録が欠ける。
    for change in changes { record(change) }
    if !exchanges.isEmpty {
      heldConversations.formUnion(exchanges.map(\.conversation))
      onEvent?(.exchangesReported(exchanges))
    }
    follow(run, slot, requests, ended: endedRequests)
    if hasHook { onEvent?(.hookReported) }
    if hasChangedState, agentState == "waiting" || agentState == "done" {
      onEvent?(.needsAttention)
    }
  }

  func endRequest(_ id: String, _ ending: RequestEnding) {
    requestsDidEnd(raisedRequests.end(id, ending, at: Date()))
  }

  private func endRequests(_ ending: RequestEnding) {
    requestsDidEnd(raisedRequests.endAll(ending, at: Date()))
  }

  private func requestsDidEnd(_ ended: [RaisedRequests.Ended]) {
    guard !ended.isEmpty else { return }
    onEvent?(.agentChanged)
    onEvent?(.requestsEnded(ended))
  }

  private func follow(
    _ run: AgentRun?, _ slot: AgentSlot, _ requests: RaisedRequests, ended: [RaisedRequests.Ended]
  ) {
    let hasChangedBesidesSlot = run != agentRun || requests != raisedRequests
    let hasChangedSlot = slot != agentSlot
    raisedRequests = requests
    agentRun = run
    agentSlot = slot
    if hasChangedBesidesSlot, !hasChangedSlot { onEvent?(.agentChanged) }
    if !ended.isEmpty { onEvent?(.requestsEnded(ended)) }
  }

  private func record(_ change: AgentSlotChange) {
    let (before, after, applied) = (change.before, change.after, change.applied)
    if let closed = before.identity {
      onEvent?(
        .identity(
          .closed(closed, origin: .agent, reason: applied.reason), at: applied.date))
    }
    clearSessionTitle()
    if let opened = after.identity {
      onEvent?(.identity(.opened(opened), at: applied.date))
    }
  }

  func applySessionTitle(_ lookup: AgentRecordLookup<String>, for identity: SessionEvent.Agent) {
    guard agentSlot.identity == identity else { return }
    let next: String?
    switch lookup {
    case .found(let title): next = TextSanitizer.sanitizeOptionalTitle(title)
    case .absent: next = nil
    case .unavailable: return
    }
    guard sessionTitle != next else { return }
    sessionTitle = next
    onEvent?(.titleChanged)
  }

  private func clearSessionTitle() {
    guard sessionTitle != nil else { return }
    sessionTitle = nil
    onEvent?(.titleChanged)
  }

  func recordDetached(origin: TabCloseOrigin) {
    guard let identity = agentSlot.identity else { return }
    onEvent?(
      .identity(
        .closed(identity, origin: origin.sessionLogOrigin, reason: nil), at: Date()))
  }

  func consumeDoneState() {
    guard agentState == "done" else { return }
    updateReport { $0.state = "idle" }
  }

  func resetAgentState() {
    guard let agentState, AgentRollup.priorityOrder.contains(agentState) else { return }
    agentRun = nil
    updateReport { $0.reset() }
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

private struct AgentSlotChange {
  let before: AgentSlot
  let after: AgentSlot
  let applied: AgentSlot.Applied
}
