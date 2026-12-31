import Foundation
import Testing

@testable import OrbeMobile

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

@MainActor final class HeldMacs: Macs {
  let sample: SampleMacs
  var start = Start.started
  var receipt = Receipt.accepted
  var canSave = true
  private(set) var attempts: [UUID] = []
  private(set) var calls = 0
  private var held: CheckedContinuation<Failure?, Never>?

  init(_ data: SampleData) { sample = SampleMacs(data) }

  func finish(_ operation: Task<Void, Never>, with failure: Failure? = nil) async {
    await waitUntilHeld()
    held?.resume(returning: failure)
    held = nil
    await operation.value
  }

  func waitUntilHeld() async {
    while held == nil { await Task.yield() }
  }

  private func hold() async throws(Failure) {
    calls += 1
    let failure = await withCheckedContinuation { held = $0 }
    if let failure { throw failure }
  }

  var all: [Mac] { sample.all }
  var now: Date { sample.now }

  func resume() {}
  func suspend() async {}

  func conversation(of tab: TabRef) -> Loading<Conversation> { sample.conversation(of: tab) }
  func screen(of tab: TabRef) -> Loading<String> { sample.screen(of: tab) }
  func content(of request: RequestRef) -> Loading<RequestContent> { sample.content(of: request) }
  func startOptions(in workspace: WorkspaceRef) -> Loading<[StartOption]> {
    sample.startOptions(in: workspace)
  }
  func keepReading(_ source: Source) async {}
  func markRead(_ tab: TabRef) { sample.markRead(tab) }

  func answer(_ request: RequestRef, with answer: Answer) async throws(Failure) -> Receipt {
    try await hold()
    _ = try await sample.answer(request, with: answer)
    return receipt
  }

  func instruct(_ tab: TabRef, _ text: String, attempt: UUID) async throws(Failure) -> Start {
    attempts.append(attempt)
    try await hold()
    if start == .started {
      _ = try await sample.instruct(tab, text, attempt: attempt)
    } else if sample.all.tab(tab)?.isDormant == true {
      sample.openWithoutReport(tab)
    }
    return start
  }

  func start(
    in workspace: WorkspaceRef, agent: StartOption.ID, prompt: String, attempt: UUID
  ) async throws(Failure) -> (TabRef, Start) {
    attempts.append(attempt)
    try await hold()
    let (tab, _) = try await sample.start(
      in: workspace, agent: agent, prompt: prompt, attempt: attempt)
    if start != .started { sample.openWithoutReport(tab) }
    return (tab, start)
  }

  func registration(from code: String) throws(Registration.CodeFailure) -> Registration {
    try sample.registration(from: code)
  }

  func register(_ registration: Registration, deviceName: String)
    async throws(Registration.Failure)
  {
    try await sample.register(registration, deviceName: deviceName)
  }

  func unregister(_ mac: Mac.ID) async -> Registration.Removal {
    canSave ? await sample.unregister(mac) : .notSaved
  }
}
