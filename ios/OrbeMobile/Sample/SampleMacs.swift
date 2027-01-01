import Foundation
import Observation

@MainActor @Observable final class SampleMacs: Macs {
  enum Operation {
    case answer, instruct, start
  }

  private(set) var all: [Mac]
  private let isReadable: Bool
  private var conversations: [TabRef: Conversation]
  private var screens: [TabRef: String]
  private var requestContents: [RequestRef: RequestContent]
  private var failuresOnce: [Operation: Failure]
  private var registrationFailureOnce: Registration.Failure?
  private(set) var confirmation: Registration.Confirmation?
  private let confirming: Registration.Confirmation?
  private let stalled: Operation?
  private let clock: () -> Date

  init(
    _ data: SampleData, isReadable: Bool = true, failingOnce failures: [Operation: Failure] = [:],
    registrationFailure: Registration.Failure? = nil,
    confirming: Registration.Confirmation? = nil, stalling stalled: Operation? = nil,
    now: @escaping () -> Date = { Date() }
  ) {
    all = data.macs
    conversations = data.conversations
    screens = data.screens
    requestContents = data.requestContents
    self.isReadable = isReadable
    failuresOnce = failures
    registrationFailureOnce = registrationFailure
    self.confirming = confirming
    self.stalled = stalled
    clock = now
  }

  var now: Date { clock() }

  func resume() {}
  func suspend() async {}

  func conversation(of tab: TabRef) -> Loading<Conversation> {
    isReadable ? .loaded(conversations[tab] ?? Conversation()) : .failed
  }

  func screen(of tab: TabRef) -> Loading<String> { read(screens[tab]) }

  func content(of request: RequestRef) -> Loading<RequestContent> { read(requestContents[request]) }

  func startOptions(in workspace: WorkspaceRef) -> Loading<[StartOption]> {
    .loaded([
      StartOption(id: "claude", label: "claude", isDefault: true),
      StartOption(id: "codex", label: "codex", isDefault: false),
      StartOption(id: "agy", label: "agy", isDefault: false),
      StartOption(id: "harness", label: "ハーネス", isDefault: false),
    ])
  }

  func keepReading(_ source: Source) async {}

  func answer(_ request: RequestRef, with answer: Answer) async throws(Failure) -> Receipt {
    try await reach(for: .answer)
    end(request, isInterrupt: interrupts(request, answer))
    return .accepted
  }

  func instruct(_ tab: TabRef, _ text: String, attempt: UUID) async throws(Failure) -> Start {
    try await reach(for: .instruct)
    conversations[tab] = Conversation(prompt: Excerpt(text: text))
    update(tab.mac) { setState(.working, of: tab.id, in: &$0) }
    return .started
  }

  func start(
    in workspace: WorkspaceRef, agent: StartOption.ID, prompt: String, attempt: UUID
  ) async throws(Failure) -> (TabRef, Start) {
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
    return (tab, .started)
  }

  func markRead(_ tab: TabRef) {
    update(tab.mac) { contents in
      guard let index = contents.tabs.firstIndex(where: { $0.id == tab.id }),
        case .done = contents.tabs[index].activity?.state
      else { return }
      contents.tabs[index].activity?.state = .idle
    }
  }

  func registration(from code: String) throws(Registration.CodeFailure) -> Registration {
    guard code == SampleData.registration.code else { throw .unrecognized }
    return SampleData.registration
  }

  func register(_ registration: Registration, deviceName: String)
    async throws(Registration.Failure)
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

  private func update(_ mac: Mac.ID, _ change: (inout Mac.Contents) -> Void) {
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
