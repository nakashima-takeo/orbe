import AppKit
import OrbeSessionLog
import OrbeTerminalWire

struct TabAgentStatus: Equatable {
  enum Message: Equatable {
    case text(String)
    case turnFailed(detail: String?)
    case harness(HarnessProjectedMessage)

    func resolve(with localization: LocalizationStore) -> String {
      switch self {
      case .text(let value): value
      case .turnFailed(let detail):
        [localization.string(.attentionTurnFailed), detail].compactMap(\.self)
          .joined(separator: ": ")
      case .harness(let message): message.resolve(with: localization)
      }
    }
  }

  let state: String
  let message: Message?
  let stateChangedAt: Date
  let inquirySessionId: String?
  let inquiryCount: Int

  init(
    state: String,
    message: Message?,
    stateChangedAt: Date,
    inquirySessionId: String? = nil,
    inquiryCount: Int = 0
  ) {
    self.state = state
    self.message = message
    self.stateChangedAt = stateChangedAt
    self.inquirySessionId = inquirySessionId
    self.inquiryCount = inquiryCount
  }
}

extension TabAgentStatus {
  init(_ report: AgentReport) {
    self.init(
      state: report.state, message: report.message.map(Message.init),
      stateChangedAt: report.stateChangedAt)
  }

  var hasFailed: Bool {
    if case .turnFailed? = message { return state == "done" }
    return false
  }
}

extension TabAgentStatus.Message {
  init(_ message: AgentReport.Message) {
    switch message {
    case .text(let message): self = .text(message.text)
    case .turnFailed(let detail): self = .turnFailed(detail: detail)
    }
  }
}

struct TabSegmentKey: Hashable {
  let isJobTab: Bool
  let groupKey: String
}

final class WorkspaceTab {
  enum Body {
    case terminal(TerminalTabBody)
    case harness(HarnessTabBody)
  }

  enum IdentityTransition: Equatable {
    case opened(SessionEvent.Agent)
    case closed(SessionEvent.Agent, origin: SessionEvent.CloseOrigin, reason: String?)
  }

  typealias ResumeSpawn = (AgentSession) -> (command: String, env: [String: String])?

  private(set) var id: Int
  let body: Body

  var group: TabGroup

  private(set) var activated = false

  var onClose: ((TabCloseOrigin) -> Void)?
  var onTitleChange: (() -> Void)?
  var onWindowCommand: ((WindowCommand) -> Void)?

  var explicitTitle: String?

  var kind: TabState.Kind {
    switch body {
    case .terminal: .terminal
    case .harness: .harness
    }
  }

  var isTerminal: Bool { kind == .terminal }

  var terminalBody: TerminalTabBody? {
    if case .terminal(let b) = body { return b }
    return nil
  }

  var harnessBody: HarnessTabBody? {
    if case .harness(let b) = body { return b }
    return nil
  }

  var agentStatus: TabAgentStatus? {
    switch body {
    case .terminal(let b): b.agentStatus
    case .harness(let b): b.projectedStatus
    }
  }

  var attentionStatus: TabAgentStatus? {
    harnessBody?.isHeldByJob == true ? nil : agentStatus
  }

  var agentState: String? { agentStatus?.state }

  var isDormantAgent: Bool {
    switch body {
    case .terminal(let b): b.isDormant
    case .harness(let b): !activated && b.isDormant && !b.isUsedByJobRun()
    }
  }

  var tabFace: GroupFacesView.TabFace? {
    switch body {
    case .terminal(let b): b.face.map { .terminal($0) }
    case .harness(let b): .harness(b.hostView)
    }
  }

  var cwd: String {
    switch body {
    case .terminal(let b): b.cwd
    case .harness(let b): b.cwd
    }
  }

  var reportedTitle: String {
    switch body {
    case .terminal(let b): b.title
    case .harness(let b): b.conversationTitle ?? ""
    }
  }

  var groupKey: String { group.key }

  var isJobTab: Bool {
    switch body {
    case .terminal(let b): b.openedByJob
    case .harness(let b): b.origin == .job
    }
  }

  var segmentKey: TabSegmentKey { TabSegmentKey(isJobTab: isJobTab, groupKey: groupKey) }

  func displayTitle(workspaceRoot: String?) -> String {
    if let e = explicitTitle, !e.isEmpty { return e }
    return derivedTitle(workspaceRoot: workspaceRoot)
  }

  func derivedTitle(workspaceRoot: String?) -> String {
    switch body {
    case .terminal(let b):
      if !b.title.isEmpty, b.title != b.cwd { return b.title }
      return TabTitle.derive(pwd: b.cwd, root: workspaceRoot)
    case .harness(let b):
      if let title = b.conversationTitle, !title.isEmpty { return title }
      return TabTitle.derive(pwd: b.cwd, root: workspaceRoot)
    }
  }

  init(
    id: Int, cwd: String, group: TabGroup, terminal: any TabTerminal, command: String? = nil,
    env: [String: String] = [:], openedByJob: Bool = false, resumeSpawn: ResumeSpawn? = nil
  ) {
    self.id = id
    let terminalBody = TerminalTabBody(
      tabId: id, terminal: terminal,
      launch: TerminalLaunch(cwd: cwd, command: command, env: env), openedByJob: openedByJob,
      resumeSpawn: resumeSpawn)
    self.body = .terminal(terminalBody)
    self.group = group
    wire(terminalBody)
  }

  init(
    id: Int,
    restoringTerminalCwd cwd: String,
    agent: AgentSession?,
    openedByJob: Bool = false,
    explicitTitle: String?,
    group: TabGroup,
    terminal: any TabTerminal,
    resumeSpawn: @escaping ResumeSpawn
  ) {
    self.id = id
    let terminalBody = TerminalTabBody(
      tabId: id, terminal: terminal, launch: TerminalLaunch(cwd: cwd), agent: agent,
      openedByJob: openedByJob, resumeSpawn: resumeSpawn)
    self.body = .terminal(terminalBody)
    self.group = group
    self.explicitTitle = explicitTitle
    wire(terminalBody)
  }

  private func wire(_ terminalBody: TerminalTabBody) {
    terminalBody.onTitleChange = { [weak self] in self?.titleChanged() }
    terminalBody.onWindowCommand = { [weak self] command in self?.onWindowCommand?(command) }
    terminalBody.onCloseRequest = { [weak self] in self?.onClose?(.process) }
  }

  init(
    id: Int,
    harnessConversationId conversationId: UUID,
    origin: HarnessConversationOrigin = .manual,
    cwd: String,
    group: TabGroup,
    translucency: ChromeTranslucency = ChromeTranslucency(),
    binding: HarnessTabBinding,
    storageScope: HarnessConversationScope? = nil,
    explicitTitle: String? = nil,
    conversationTitle: String? = nil,
    rebind: HarnessTabBody.Rebind? = nil
  ) {
    self.id = id
    let hostView = HarnessTabHostView(translucency: translucency)
    let harnessBody = HarnessTabBody(
      conversationId: conversationId,
      origin: origin,
      cwd: cwd,
      hostView: hostView,
      binding: binding,
      storageScope: storageScope,
      conversationTitle: conversationTitle,
      rebind: rebind
    )
    self.body = .harness(harnessBody)
    self.group = group
    self.explicitTitle = explicitTitle
    hostView.onWindowCommand = { [weak self] command in self?.onWindowCommand?(command) }
    harnessBody.onTitleChange = { [weak self] in self?.titleChanged() }
  }

  func focus(in window: NSWindow) {
    switch body {
    case .terminal(let b):
      window.makeFirstResponder(b.face?.focusTarget)
    case .harness(let b):
      b.hostView.focus(in: window)
    }
  }

  @MainActor
  func refreshHarnessWorkingLocation() {
    harnessBody?.hostView.streamModel?.refreshWorkingLocation()
  }

  func recordMaterializationStarted() {
    guard !activated else { return }
    activated = true
    switch body {
    case .terminal(let b):
      b.materialize()
    case .harness(let b):
      b.materialize()
    }
  }

  func reconnect(to running: RunningTerminal, agent: AgentSlot) {
    activated = true
    terminalBody?.reconnect(to: running, agent: agent)
  }

  func returnToDormant(with terminal: any TabTerminal) -> (any TabTerminal)? {
    guard let terminalBody else { return nil }
    activated = false
    return terminalBody.returnToDormant(with: terminal)
  }

  func renumber(_ id: Int, with terminal: (any TabTerminal)?) -> (any TabTerminal)? {
    self.id = id
    return terminal.flatMap { terminalBody?.renumber(id, with: $0) }
  }

  func recordDetached(origin: TabCloseOrigin) {
    switch body {
    case .terminal(let b):
      b.recordDetached(origin: origin)
    case .harness:
      break
    }
  }

  private func titleChanged() {
    ControlServer.shared.emit(.title(tabId: id, title: reportedTitle))
    onTitleChange?()
  }

  func tabState() -> TabState {
    switch body {
    case .terminal(let b):
      b.tabState(explicitTitle: explicitTitle)
    case .harness(let b):
      .harness(
        cwd: b.cwd, conversationId: b.conversationId, explicitTitle: explicitTitle, id: id)
    }
  }

  deinit {
    ControlServer.shared.emit(.tabClosed(tabId: id))
  }

  enum Location: Equatable {
    case cwd(String)
    case root(String)
    case file(root: String, relative: String)
    case absolute(String)
    case pullRequest(number: Int, root: String)
  }
}
