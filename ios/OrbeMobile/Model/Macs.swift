import Foundation

@MainActor protocol Macs: AnyObject, Sendable {
  var all: [Mac] { get }
  var now: Date { get }

  func resume()
  func suspend() async

  func conversation(of tab: TabRef) -> Loading<Conversation>
  func screen(of tab: TabRef) -> Loading<String>
  func content(of request: RequestRef) -> Loading<RequestContent>
  func startOptions(in workspace: WorkspaceRef) -> Loading<[StartOption]>
  func keepReading(_ source: Source) async

  func answer(_ request: RequestRef, with answer: Answer) async throws(Failure) -> Receipt
  func instruct(_ tab: TabRef, _ text: String, attempt: UUID) async throws(Failure) -> Start
  func start(
    in workspace: WorkspaceRef, agent: StartOption.ID, prompt: String, attempt: UUID
  ) async throws(Failure) -> (TabRef, Start)
  func markRead(_ tab: TabRef)

  func registration(from code: String) throws(Registration.CodeFailure) -> Registration
  var confirmation: Registration.Confirmation? { get }
  func register(_ registration: Registration, deviceName: String)
    async throws(Registration.Failure)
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
  case startOptions(WorkspaceRef)
}

enum Receipt: Equatable, Sendable {
  case accepted, alreadyAnswered
}

enum Start: Equatable, Sendable {
  case started
  case notStarted(message: String?)
}
