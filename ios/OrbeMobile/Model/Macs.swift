import Foundation

@MainActor protocol Macs: AnyObject, Sendable {
  var all: [Mac] { get }
  var now: Date { get }

  func resume()
  func suspend() async

  func conversation(of tab: TabRef) -> Loading<Conversation>
  func screen(of tab: TabRef) -> Loading<String>
  func completionDate(of source: Source) -> Date?
  func content(of request: RequestRef) -> Loading<RequestContent>
  func content(of start: StartRef) -> Loading<Mac.Start.Content>
  func startOptions(in workspace: WorkspaceRef) -> Loading<[StartOption]>
  func worktreeSources(in workspace: WorkspaceRef) -> Loading<WorktreeSources>
  func latestWorktreeSources(in workspace: WorkspaceRef) -> Loading<WorktreeSources>
  func keepReading(_ source: Source) async
  @discardableResult func read(_ source: Source) async -> Bool

  func answer(_ request: RequestRef, with answer: Answer) async throws(Failure) -> Receipt
  func instruct(_ tab: TabRef, _ text: String, attempt: UUID) async throws(Failure)
    -> InstructionResult
  func queue(_ text: String, in tab: TabRef, attempt: UUID) async throws(Failure) -> QueueResult
  func cancel(_ instruction: QueuedRef) async throws(Failure) -> QueueCancelResult
  func start(
    in workspace: WorkspaceRef, from source: WorktreeSource.ID?, agent: StartOption.ID,
    prompt: String, attempt: UUID
  ) async throws(Failure) -> StartResult
  func cancel(_ start: StartRef) async throws(Failure) -> CancelResult
  func dismiss(_ start: StartRef) async throws(Failure)
  func markRead(_ tab: TabRef)
  func markRead(_ tab: TabRef, at date: Date)

  func registration(from code: String) throws(Registration.CodeFailure) -> Registration
  // 最後に登録したときの名前。
  var deviceName: String? { get }
  var confirmation: Registration.Confirmation? { get }
  func register(_ registration: Registration, deviceName: String)
    async throws(Registration.Failure) -> Registration.Outcome
  func accept(_ confirmation: Registration.Confirmation)
  func reject(_ confirmation: Registration.Confirmation) async
  func cancelRegistration()
  func unregister(_ mac: Mac.ID) async -> Registration.Removal
}

enum Loading<Value: Equatable & Sendable>: Equatable, Sendable {
  case loading
  case loaded(Value)
  case failed
}

enum Source: Hashable, Sendable {
  case conversation(TabRef)
  case screen(TabRef)
  case request(RequestRef)
  case start(StartRef)
  case startOptions(WorkspaceRef)
  case worktreeSources(WorkspaceRef)
  case latestWorktreeSources(WorkspaceRef)
}

enum Receipt: Equatable, Sendable {
  case accepted, alreadyAnswered
}

enum InstructionResult: Equatable, Sendable {
  case started
  case notStarted(message: String?, at: Date? = nil)
}

enum QueueResult: Equatable, Sendable {
  case queued(isListed: Bool)
  case sent(InstructionResult)
}

enum QueueCancelResult: Equatable, Sendable {
  case cancelled, gone, unconfirmed
}

enum CancelResult: Equatable, Sendable {
  case cancelled, notCancelled
}

enum StartResult: Equatable, Sendable {
  case received
  case opened(TabRef, InstructionResult)
}
