import Foundation
import Observation

@MainActor @Observable final class SampleMacs: Macs {
  enum Operation {
    case answer, instruct, queue, cancelQueued, start, cancel, dismiss
  }

  private(set) var all: [Mac]
  private let isReadable: Bool
  private var conversations: [TabRef: Conversation]
  private var screens: [TabRef: String]
  private var requestContents: [RequestRef: RequestContent]
  private let startContents: [StartRef: Mac.Start.Content]
  private var failuresOnce: [Operation: Failure]
  private var registrationFailureOnce: Registration.Failure?
  private(set) var deviceName: String?
  private(set) var confirmation: Registration.Confirmation?
  private let confirming: Registration.Confirmation?
  private let sources: WorktreeSources
  private let stalled: Operation?
  private let clock: () -> Date

  init(
    _ data: SampleData, isReadable: Bool = true, failingOnce failures: [Operation: Failure] = [:],
    registrationFailure: Registration.Failure? = nil,
    confirming: Registration.Confirmation? = nil, stalling stalled: Operation? = nil,
    sources: WorktreeSources = SampleData.worktreeSources,
    now: @escaping () -> Date = { Date() }
  ) {
    all = data.macs
    conversations = data.conversations
    screens = data.screens
    requestContents = data.requestContents
    startContents = data.startContents
    self.isReadable = isReadable
    failuresOnce = failures
    registrationFailureOnce = registrationFailure
    self.confirming = confirming
    self.stalled = stalled
    self.sources = sources
    clock = now
  }

  var now: Date { clock() }

  func resume() {}
  func suspend() async {}

  func conversation(of tab: TabRef) -> Loading<Conversation> {
    guard isReadable else { return .failed }
    var conversation = conversations[tab] ?? Conversation()
    let isInProgress = all.tab(tab)?.isInProgress == true
    conversation.isInProgress = isInProgress
    conversation.isAwaitingResponse = isInProgress
    conversation.isPromptSentHere = isInProgress && conversation.isPromptSentHere
    return .loaded(conversation)
  }

  func screen(of tab: TabRef) -> Loading<String> { read(screens[tab]) }

  func completionDate(of source: Source) -> Date? {
    guard isReadable else { return nil }
    switch source {
    case .conversation(let tab):
      guard case .done = all.tab(tab)?.activity?.state else { return nil }
      return all.tab(tab)?.activity?.changedAt
    case .screen(let tab):
      guard screens[tab] != nil, case .done = all.tab(tab)?.activity?.state else { return nil }
      return all.tab(tab)?.activity?.changedAt
    case .request, .start, .startOptions, .worktreeSources, .latestWorktreeSources:
      return nil
    }
  }

  func content(of request: RequestRef) -> Loading<RequestContent> { read(requestContents[request]) }

  func content(of start: StartRef) -> Loading<Mac.Start.Content> { read(startContents[start]) }

  func startOptions(in workspace: WorkspaceRef) -> Loading<[StartOption]> {
    .loaded([
      StartOption(id: "claude", label: "claude", isDefault: true),
      StartOption(id: "codex", label: "codex", isDefault: false),
      StartOption(id: "agy", label: "agy", isDefault: false),
      StartOption(id: "harness", label: "ハーネス", isDefault: false),
    ])
  }

  func worktreeSources(in workspace: WorkspaceRef) -> Loading<WorktreeSources> { .loaded(sources) }

  func latestWorktreeSources(in workspace: WorkspaceRef) -> Loading<WorktreeSources> {
    .loaded(sources)
  }

  func keepReading(_ source: Source) async {}
  func read(_ source: Source) async -> Bool { true }

  func answer(_ request: RequestRef, with answer: Answer) async throws(Failure) -> Receipt {
    try await reach(for: .answer)
    end(request, isInterrupt: interrupts(request, answer))
    return .accepted
  }

  func instruct(_ tab: TabRef, _ text: String, attempt: UUID) async throws(Failure)
    -> InstructionResult
  {
    try await reach(for: .instruct)
    conversations[tab] = (conversations[tab] ?? Conversation()).followed(by: text)
    setState(.working, of: tab)
    return .started
  }

  func queue(_ text: String, in tab: TabRef, attempt: UUID) async throws(Failure) -> QueueResult {
    try await reach(for: .queue)
    change(tab) { $0.queued.append(Mac.QueuedInstruction(id: attempt, text: text)) }
    return .queued(isListed: true)
  }

  func cancel(_ instruction: QueuedRef) async throws(Failure) -> QueueCancelResult {
    try await reach(for: .cancelQueued)
    guard all.lists(instruction) else { return .gone }
    change(instruction.tab) { tab in tab.queued.removeAll { $0.id == instruction.id } }
    return .cancelled
  }

  func start(
    in workspace: WorkspaceRef, from source: WorktreeSource.ID?, agent: StartOption.ID,
    prompt: String, attempt: UUID
  ) async throws(Failure) -> StartResult {
    try await reach(for: .start)
    let last = all[workspace.mac]?.contents?.tabs.map(\.id).max() ?? 0
    let tab = TabRef(mac: workspace.mac, id: last + 1)
    conversations[tab] = Conversation(prompt: Excerpt(text: prompt))
    update(workspace.mac) { contents in
      contents.tabs.append(
        Mac.Tab(
          id: tab.id, workspaceID: workspace.id, title: prompt,
          kind: agent == "harness" ? .harness : .terminal,
          agent: agent == "harness" ? "claude" : agent,
          activity: Mac.Activity(state: .working, changedAt: now)))
    }
    return .opened(tab, .started)
  }

  func cancel(_ start: StartRef) async throws(Failure) -> CancelResult {
    try await reach(for: .cancel)
    update(start.mac) { contents in
      guard let index = contents.starts.firstIndex(where: { $0.id == start.id }) else { return }
      contents.starts[index].state = .failed
      contents.starts[index].message = "取り消しました。"
    }
    return .cancelled
  }

  func dismiss(_ start: StartRef) async throws(Failure) {
    try await reach(for: .dismiss)
    update(start.mac) { contents in
      if let dismissed = contents.starts.first(where: { $0.id == start.id }),
        [.failed, .notStarted].contains(dismissed.state),
        let failedAt = dismissed.stateChangedAt
      {
        for index in contents.tabs.indices {
          let tab = contents.tabs[index]
          if tab.startID == start.id, tab.isUnconnectedHarness,
            let activity = tab.activity, case .done = activity.state,
            activity.changedAt == failedAt
          {
            contents.tabs[index].activity = nil
          }
        }
      }
      contents.starts.removeAll { $0.id == start.id }
    }
  }

  func markRead(_ tab: TabRef) {
    guard let date = all.tab(tab)?.activity?.changedAt else { return }
    markRead(tab, at: date)
  }

  func markRead(_ tab: TabRef, at date: Date) {
    update(tab.mac) { contents in
      guard let index = contents.tabs.firstIndex(where: { $0.id == tab.id }),
        let activity = contents.tabs[index].activity,
        case .done = activity.state, activity.changedAt == date
      else { return }
      if contents.tabs[index].isUnconnectedHarness {
        contents.tabs[index].activity = nil
      } else {
        contents.tabs[index].activity?.state = .idle
      }
    }
  }

  func registration(from code: String) throws(Registration.CodeFailure) -> Registration {
    guard code == SampleData.registration.code else { throw .unrecognized }
    return SampleData.registration
  }

  func register(_ registration: Registration, deviceName: String)
    async throws(Registration.Failure) -> Registration.Outcome
  {
    if let failure = registrationFailureOnce {
      registrationFailureOnce = nil
      throw failure
    }
    if let confirming {
      confirmation = confirming
      for await confirmation in Observations({ self.confirmation }) where confirmation == nil {
        throw .rejected
      }
    }
    all.removeAll { $0.id == registration.macID }
    all.append(
      Mac(
        id: registration.macID, name: registration.macName, link: .connected,
        contents: Mac.Contents(workspaces: [SampleData.home])))
    self.deviceName = deviceName
    return .registered
  }

  func accept(_ confirmation: Registration.Confirmation) { self.confirmation?.isAccepted = true }
  func reject(_ confirmation: Registration.Confirmation) async { self.confirmation = nil }
  func cancelRegistration() { confirmation = nil }

  func unregister(_ mac: Mac.ID) async -> Registration.Removal {
    let isConnected = all[mac]?.outage == nil
    all.removeAll { $0.id == mac }
    return isConnected ? .confirmed : .unconfirmed
  }

  func endOnMac(_ request: RequestRef) { end(request) }

  func setAnswerable(_ isAnswerable: Bool, _ request: RequestRef) {
    update(request.mac) { contents in
      guard let index = contents.requests.firstIndex(where: { $0.id == request.id }) else { return }
      contents.requests[index].isAnswerable = isAnswerable
    }
  }

  func setState(_ state: Mac.AgentState, of tab: TabRef) {
    update(tab.mac) { setState(state, of: tab.id, in: &$0) }
  }

  func stopAccepting(_ tab: TabRef) {
    change(tab) { $0.acceptsInstruction = false }
  }

  func sleep(_ tab: TabRef) {
    change(tab) { row in
      row.isDormant = true
      row.acceptsInstruction = true
    }
  }

  func openWithoutReport(_ tab: TabRef) {
    change(tab) { row in
      if row.kind == .terminal { row.agent = nil }
      row.activity = nil
      row.isDormant = false
      row.acceptsInstruction = false
    }
  }

  func sendQueued(in tab: TabRef) {
    guard let next = all.tab(tab)?.queued.first else { return }
    change(tab) { $0.queued.removeFirst() }
    conversations[tab]?.prompt = Excerpt(text: next.text)
    conversations[tab]?.response?.answersPrompt = false
    conversations[tab]?.isPromptSentHere = false
  }

  func closeTab(_ tab: TabRef) {
    update(tab.mac) { contents in contents.tabs.removeAll { $0.id == tab.id } }
  }

  private func read<Value>(_ value: Value?) -> Loading<Value> {
    value.map { isReadable ? .loaded($0) : .failed } ?? .failed
  }

  private func end(_ request: RequestRef, isInterrupt: Bool = false) {
    update(request.mac) { contents in
      guard let owner = contents.requests.first(where: { $0.id == request.id })?.owner
      else { return }
      contents.requests.removeAll { $0.id == request.id || (isInterrupt && $0.owner == owner) }
      guard case .tab(let id) = owner, !contents.requests.contains(where: { $0.owner == owner })
      else { return }
      if isInterrupt { screens[TabRef(mac: request.mac, id: id)] = SampleTexts.interruptedScreen }
      setState(isInterrupt ? .idle : .working, of: id, in: &contents)
    }
  }

  private func interrupts(_ request: RequestRef, _ answer: Answer) -> Bool {
    guard case .choice(let id, _) = answer else { return false }
    return requestContents[request]?.choices.first { $0.id == id }?.kind == .interrupt
  }

  private func reach(for operation: Operation) async throws(Failure) {
    if operation == stalled { try? await Task.sleep(for: .seconds(24 * 60 * 60)) }
    if let failure = failuresOnce.removeValue(forKey: operation) { throw failure }
  }

  private func change(_ tab: TabRef, _ change: (inout Mac.Tab) -> Void) {
    update(tab.mac) { contents in
      guard let index = contents.tabs.firstIndex(where: { $0.id == tab.id }) else { return }
      change(&contents.tabs[index])
    }
  }

  func update(_ mac: Mac.ID, _ change: (inout Mac.Contents) -> Void) {
    guard let index = all.firstIndex(where: { $0.id == mac }), var contents = all[index].contents
    else { return }
    change(&contents)
    all[index].contents = contents
  }

  private func setState(
    _ state: Mac.AgentState, of tab: Mac.Tab.ID, in contents: inout Mac.Contents
  ) {
    guard let index = contents.tabs.firstIndex(where: { $0.id == tab }) else { return }
    contents.tabs[index].activity = Mac.Activity(state: state, changedAt: now)
    contents.tabs[index].acceptsInstruction = state == .idle
  }
}
