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
  var holdsRequests: () -> Bool = { false }

  private(set) var launch: TerminalLaunch
  private(set) var title = ""
  private var reportedCwd: String?
  var cwd: String { reportedCwd ?? launch.cwd }

  private(set) var sessionTitle: String?

  private(set) var agent = TerminalAgent() {
    didSet {
      if let identity = oldValue.slot.identity { heldConversations.insert(identity) }
      if agentState != oldValue.report?.state { emitAgentState() }
      if agent != oldValue { onEvent?(.agentChanged) }
    }
  }

  // 会話は、CLI が終わるか別の会話に替わると agentSlot から離れるが、記録はタブを閉じるまで残る。
  private var heldConversations: Set<SessionEvent.Agent> = []
  var conversations: Set<SessionEvent.Agent> {
    agentSlot.identity.map { heldConversations.union([$0]) } ?? heldConversations
  }

  var agentSlot: AgentSlot { agent.slot }
  var agentReport: AgentReport? { agent.report }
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
    if let agent, agent.sessionId != nil { self.agent.slot = .dormant(agent) }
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
    requestsDidEnd(agent.end(leaving: .none))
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
    let resumable = agentSlot.session.flatMap { $0.sessionId != nil ? $0 : nil }
    let endedRequests = agent.end(leaving: resumable.map(AgentSlot.dormant) ?? AgentSlot.none)
    if !hadState { emitAgentState() }
    requestsDidEnd(endedRequests)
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
    case .inputReady:
      if agent.hasCompletedTurn { onEvent?(.awaitsInstruction) }
    }
  }

  func materialize() {
    mayHaveShell = true
    hasEndedShell = false
    if case .dormant(let session) = agentSlot {
      let identity = agentSlot.identity
      let prepared = preparedResume
      preparedResume = nil
      if let spawn = prepared ?? resumeSpawn?(session, launch.cwd) {
        launch.command = spawn.command
        launch.env = spawn.env
        agent.slot = .live(session: session, report: nil)
        if let identity { onEvent?(.identity(.opened(identity), at: Date())) }
      } else {
        agent.slot = .none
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
    agent = TerminalAgent(kept)
    receive(.pwd(running.workingDirectory))
    onEvent?(.titleChanged)
    terminal.reconnect(to: running)
  }

  // 途中の状態を 1 つずつ入れると、開き直した直後に、過ぎた状態の通知とイベントが続けて出る。
  func applyReports(_ reports: [TerminalReport], receivedAt: Date = Date()) {
    var next = agent
    var endedRequests: [RaisedRequests.Ended] = []
    var hasChangedState = false
    var hasHook = false
    var changes: [AgentSlotChange] = []
    var exchanges: [ExchangeReport] = []
    for report in reports {
      let before = next
      let (applied, ended) = next.apply(report, receivedAt: receivedAt, holds: holdsRequests)
      endedRequests += ended
      if next.report?.state != before.report?.state { hasChangedState = true }
      guard let applied else { continue }
      if case .hook = report { hasHook = true }
      if let exchange = applied.exchange { exchanges.append(exchange) }
      if before.slot.identity != next.slot.identity {
        changes.append(AgentSlotChange(before: before.slot, after: next.slot, applied: applied))
      }
    }
    // agent を変えると、端末ホストに預ける。その後に落ちると、もう一度届いた報告では同一性が変わらず、記録が欠ける。
    for change in changes { record(change) }
    if !exchanges.isEmpty {
      heldConversations.formUnion(exchanges.map(\.conversation))
      onEvent?(.exchangesReported(exchanges))
    }
    agent = next
    requestsDidEnd(endedRequests)
    if hasHook { onEvent?(.hookReported) }
    callForAttention(hasChangedState: hasChangedState)
  }

  // 先に次の指示を送る。送ると既読になり、完了の通知は出ない。
  private func callForAttention(hasChangedState: Bool) {
    if agent.hasCompletedTurn { onEvent?(.awaitsInstruction) }
    if hasChangedState, agentState == "waiting" || agentState == "done" {
      onEvent?(.needsAttention)
    }
  }

  func endRequest(_ id: String, _ ending: RequestEnding) {
    requestsDidEnd(agent.raised.end(id, ending, at: Date()))
  }

  // 画面に出させた確認の ID を返す。
  func showHeldRequests(where isShowing: (RaisedRequest) -> Bool = { _ in true }) -> [String] {
    agent.raised.showHeld(where: isShowing)
  }

  private func requestsDidEnd(_ ended: [RaisedRequests.Ended]) {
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
    agent.markRead()
  }

  func beginNextTurn(with instruction: String) {
    agent.beginNextTurn()
    submit(instruction)
  }

  func resetAgentState() {
    guard let agentState, AgentRollup.priorityOrder.contains(agentState) else { return }
    requestsDidEnd(agent.reset())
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
