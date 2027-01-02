import Foundation
import Observation
import Testing

@testable import OrbeMobile

@MainActor @discardableResult func wait(
  sourceLocation: SourceLocation = #_sourceLocation,
  until isReady: @escaping @MainActor @Sendable () -> Bool
) async -> Bool {
  let waiting = Task {
    for await ready in Observations({ isReady() }) where ready { return true }
    return false
  }
  let limit = Task {
    try await Task.sleep(for: .seconds(10))
    waiting.cancel()
  }
  defer { limit.cancel() }
  let isMet = await waiting.value
  if !isMet { Issue.record("待っていた状態になりませんでした", sourceLocation: sourceLocation) }
  return isMet
}

extension Conversation {
  var inProgress: Conversation {
    var conversation = self
    conversation.isInProgress = true
    conversation.isAwaitingResponse = true
    return conversation
  }

  var sentHere: Conversation {
    var conversation = inProgress
    conversation.isPromptSentHere = true
    return conversation
  }
}

extension Detail.Body {
  static func working(on prompt: String, after response: String? = nil) -> Detail.Body {
    .content(.conversation(Conversation("", response: response).followed(by: prompt)), .working)
  }
}

struct NotRequest: Error {
  let body: Detail.Body
}

@MainActor extension AppState {
  static func sample(
    including extra: SampleData.Extra? = nil,
    failingOnce failures: [SampleMacs.Operation: Failure] = [:], now: Date = Date()
  ) -> AppState {
    let data = SampleData(now: now, including: extra)
    return AppState(macs: SampleMacs(data, failingOnce: failures, now: { now }))
  }

  func detail(_ subject: Subject) throws -> Detail { try #require(Detail(subject, in: self)) }

  @discardableResult func show() -> Detail? {
    guard case .detail(let subject) = path.last else { return nil }
    let detail = shownDetail(of: subject)
    shown = detail.map { (subject, $0) }
    return detail
  }

  func request(of subject: Subject) throws -> (RequestRef, RequestContent) {
    let body = try detail(subject).body
    guard case .request(let ref, let content, nil) = body else { throw NotRequest(body: body) }
    return (ref, content)
  }

  func choose(_ label: String, for subject: Subject, text: String? = nil) async throws {
    let (ref, content) = try request(of: subject)
    let choice = try #require(content.choices.first { $0.label == label })
    await choose(choice, for: ref, text: text)
  }

  func instruct(_ tab: TabRef, _ text: String) async {
    self[instruction: tab].text = text
    await instruct(tab)
  }
}

@MainActor @Observable final class HeldMacs: Macs {
  let sample: SampleMacs
  var start = InstructionResult.started
  var listsStarts = false
  var startContent: Loading<Mac.Start.Content>?
  var sources: Loading<WorktreeSources>?
  var cancelResult = CancelResult.cancelled
  var queueResult: QueueResult?
  var queueCancelResult: QueueCancelResult?
  var receipt = Receipt.accepted
  var canSave = true
  var registrationOutcome: Registration.Outcome?
  private(set) var attempts: [UUID] = []
  private(set) var calls = 0
  private var held: CheckedContinuation<Failure?, Never>?

  init(_ data: SampleData) { sample = SampleMacs(data) }

  func finish(
    _ operation: Task<Void, Never>, with failure: Failure? = nil,
    sourceLocation: SourceLocation = #_sourceLocation
  ) async {
    guard await waitUntilHeld(sourceLocation: sourceLocation) else { return }
    held?.resume(returning: failure)
    held = nil
    await operation.value
  }

  @discardableResult func waitUntilHeld(
    sourceLocation: SourceLocation = #_sourceLocation
  ) async -> Bool {
    await wait(sourceLocation: sourceLocation) { self.held != nil }
  }

  private func hold() async throws(Failure) {
    calls += 1
    guard held == nil else { return }
    let failure = await withCheckedContinuation { held = $0 }
    if let failure { throw failure }
  }

  var all: [Mac] { sample.all }
  var now: Date { sample.now }

  func resume() {}
  func suspend() async {}

  func conversation(of tab: TabRef) -> Loading<Conversation> { sample.conversation(of: tab) }
  func screen(of tab: TabRef) -> Loading<String> { sample.screen(of: tab) }
  func completionDate(of source: Source) -> Date? { sample.completionDate(of: source) }
  func content(of request: RequestRef) -> Loading<RequestContent> { sample.content(of: request) }
  func content(of start: StartRef) -> Loading<Mac.Start.Content> {
    startContent ?? sample.content(of: start)
  }
  func startOptions(in workspace: WorkspaceRef) -> Loading<[StartOption]> {
    sample.startOptions(in: workspace)
  }
  func worktreeSources(in workspace: WorkspaceRef) -> Loading<WorktreeSources> {
    sources ?? sample.worktreeSources(in: workspace)
  }
  func latestWorktreeSources(in workspace: WorkspaceRef) -> Loading<WorktreeSources> {
    sample.latestWorktreeSources(in: workspace)
  }
  func keepReading(_ source: Source) async {}
  func read(_ source: Source) async -> Bool { true }
  func markRead(_ tab: TabRef) { sample.markRead(tab) }
  func markRead(_ tab: TabRef, at date: Date) { sample.markRead(tab, at: date) }

  func answer(_ request: RequestRef, with answer: Answer) async throws(Failure) -> Receipt {
    try await hold()
    _ = try await sample.answer(request, with: answer)
    return receipt
  }

  func instruct(_ tab: TabRef, _ text: String, attempt: UUID) async throws(Failure)
    -> InstructionResult
  {
    attempts.append(attempt)
    try await hold()
    if start == .started {
      _ = try await sample.instruct(tab, text, attempt: attempt)
    } else if sample.all.tab(tab)?.isDormant == true {
      sample.openWithoutReport(tab)
    }
    return start
  }

  func queue(_ text: String, in tab: TabRef, attempt: UUID) async throws(Failure) -> QueueResult {
    attempts.append(attempt)
    try await hold()
    if let queueResult { return queueResult }
    return try await sample.queue(text, in: tab, attempt: attempt)
  }

  func cancel(_ instruction: QueuedRef) async throws(Failure) -> QueueCancelResult {
    try await hold()
    if let queueCancelResult { return queueCancelResult }
    return try await sample.cancel(instruction)
  }

  func start(
    in workspace: WorkspaceRef, from source: WorktreeSource.ID?, agent: StartOption.ID,
    prompt: String, attempt: UUID
  ) async throws(Failure) -> StartResult {
    attempts.append(attempt)
    try await hold()
    if listsStarts {
      sample.update(workspace.mac) {
        $0.starts.append(
          Mac.Start(
            id: attempt, workspaceID: workspace.id, agent: agent, state: .starting, excerpt: prompt)
        )
      }
      return .received
    }
    let result = try await sample.start(
      in: workspace, from: source, agent: agent, prompt: prompt, attempt: attempt)
    guard case .opened(let tab, _) = result, start != .started else { return result }
    sample.openWithoutReport(tab)
    return .opened(tab, start)
  }

  func cancel(_ start: StartRef) async throws(Failure) -> CancelResult {
    try await hold()
    return cancelResult
  }

  func dismiss(_ start: StartRef) async throws(Failure) { try await sample.dismiss(start) }

  func registration(from code: String) throws(Registration.CodeFailure) -> Registration {
    try sample.registration(from: code)
  }

  func register(_ registration: Registration, deviceName: String)
    async throws(Registration.Failure) -> Registration.Outcome
  {
    if let registrationOutcome { return registrationOutcome }
    return try await sample.register(registration, deviceName: deviceName)
  }

  var deviceName: String? { sample.deviceName }
  var confirmation: Registration.Confirmation? { sample.confirmation }
  func accept(_ confirmation: Registration.Confirmation) { sample.accept(confirmation) }
  func reject(_ confirmation: Registration.Confirmation) async { await sample.reject(confirmation) }
  func cancelRegistration() { sample.cancelRegistration() }

  func unregister(_ mac: Mac.ID) async -> Registration.Removal {
    canSave ? await sample.unregister(mac) : .notSaved
  }
}
