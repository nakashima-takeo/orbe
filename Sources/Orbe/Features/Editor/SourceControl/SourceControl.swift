import Foundation

@MainActor
protocol SourceControlObserver: AnyObject {
  func sourceControl(
    _ control: SourceControl, firstStepDidFinish operation: SourceControl.Operation,
    outcome: SourceControl.FirstStepOutcome)
  func sourceControl(_ control: SourceControl, operationDidFinish kind: SourceControl.Kind)
}

@MainActor @Observable
final class SourceControl {
  enum Kind: Equatable {
    case stage, unstage, discard
    case commit, amend, undo
    case pull, push, fetch
    case sync
    case publish
    case commitAndPush

    var isNetwork: Bool {
      switch self {
      case .pull, .push, .fetch, .sync, .publish, .commitAndPush: true
      default: false
      }
    }

    var rewritesHead: Bool { self == .amend || self == .undo }

    var pushesFirst: Bool { self == .push || self == .publish }
  }

  enum Step: Equatable {
    case stage, unstage, discard, commit, amend, undo
    case network(NetworkStep)

    var reportsProgress: Bool {
      if case .network = self { return true }
      return false
    }

    var isCommit: Bool { self == .commit || self == .amend || self == .undo }
  }

  enum NetworkStep: Equatable {
    case pull, push, fetch
  }

  @MainActor @Observable
  final class Operation {
    let kind: Kind
    fileprivate(set) var step: Step
    fileprivate(set) var isRunning = false
    fileprivate(set) var isLong = false
    fileprivate(set) var progress: String?
    @ObservationIgnored fileprivate(set) var order = 0
    @ObservationIgnored fileprivate var write: RootFiles.Write?
    @ObservationIgnored fileprivate var withdraw: (() -> Void)?
    @ObservationIgnored fileprivate(set) var isStopped = false
    @ObservationIgnored fileprivate var hasFinishedFirstStep = false
    @ObservationIgnored let files: RootFiles
    @ObservationIgnored var autoFetch: ScmAutoFetch?
    @ObservationIgnored var partialToken: PartialWriteToken?
    @ObservationIgnored fileprivate let longDelay = EditorDelay()

    fileprivate init(kind: Kind, step: Step, files: RootFiles) {
      self.kind = kind
      self.step = step
      self.files = files
    }

    func stop() {
      isStopped = true
      partialToken?.markFailed()
      if let withdraw {
        self.withdraw = nil
        return withdraw()
      }
      write?.cancel()
    }
  }

  enum FirstStepOutcome: Equatable {
    case passed
    case failed
    case failedAfterStaging

    init(_ failure: GitWriteFailure?) {
      self = failure == nil ? .passed : .failed
    }

    init(_ commit: GitCommitOutcome) {
      switch commit {
      case .committed: self = .passed
      case .failed(_, let stagedFirst): self = stagedFirst ? .failedAfterStaging : .failed
      }
    }
  }

  struct Failure: Equatable {
    let kind: Kind
    let cause: FailureCause
  }

  enum FailureCause: Equatable {
    case git(GitWriteFailure)
    case networkBusy
    case rewriteDuringNetwork
    case pushDuringRewrite
    case unsavedForPartial
    case diskChangedForPartial
  }

  static let longAfter: TimeInterval = 0.3

  let root: String
  var message = ""
  private(set) var operations: [Operation] = []
  private(set) var failure: Failure?
  @ObservationIgnored private var observers: [WeakObserver] = []
  @ObservationIgnored private var nextOrder = 0

  private struct WeakObserver {
    weak var value: SourceControlObserver?
  }

  private static var registry: [String: SourceControl] = [:]

  static func shared(for root: String) -> SourceControl {
    if let live = registry[root] { return live }
    let control = SourceControl(root: root)
    registry[root] = control
    return control
  }

  private init(root: String) {
    self.root = root
  }

  var isNetworking: Bool { operations.contains { $0.kind.isNetwork } }

  var isCommitting: Bool { operations.contains { $0.step.isCommit } }

  var cardOperation: Operation? {
    operations.filter { $0.isRunning && $0.isLong }.max { $0.order < $1.order }
  }

  func addObserver(_ observer: SourceControlObserver) {
    observers.removeAll { $0.value == nil || $0.value === observer }
    observers.append(WeakObserver(value: observer))
  }

  func removeObserver(_ observer: SourceControlObserver) {
    observers.removeAll { $0.value == nil || $0.value === observer }
  }

  func clearFailure() {
    failure = nil
  }

  func reportFailure(_ kind: Kind, cause: FailureCause) {
    failure = Failure(kind: kind, cause: cause)
  }

  func enqueue(_ kind: Kind, _ step: Step) -> Operation? {
    if let cause = refusal(of: kind) {
      failure = Failure(kind: kind, cause: cause)
      return nil
    }
    failure = nil
    let operation = Operation(kind: kind, step: step, files: RootFiles.shared(for: root))
    operations.append(operation)
    return operation
  }

  private func refusal(of kind: Kind) -> FailureCause? {
    if kind.isNetwork && isNetworking { return .networkBusy }
    if kind.rewritesHead && isNetworking { return .rewriteDuringNetwork }
    if kind.pushesFirst && operations.contains(where: { $0.kind.rewritesHead }) {
      return .pushDuringRewrite
    }
    return nil
  }

  func attach(_ write: RootFiles.Write, step: Step, to operation: Operation) {
    operation.step = step
    operation.write = write
    operation.progress = nil
    write.whenStarted { [weak self, weak operation] in
      guard let self, let operation, !operation.isRunning else { return }
      begin(operation)
    }
  }

  func beginYielding(_ operation: Operation, before step: Step, withdraw: @escaping () -> Void) {
    operation.step = step
    operation.write = nil
    operation.progress = nil
    operation.withdraw = withdraw
    if !operation.isRunning { begin(operation) }
  }

  func endYielding(_ operation: Operation) {
    operation.withdraw = nil
    operation.isRunning = false
    operation.longDelay.cancel()
  }

  private func begin(_ operation: Operation) {
    nextOrder += 1
    operation.order = nextOrder
    operation.isRunning = true
    operation.longDelay.run(after: Self.longAfter) { [weak operation] in
      guard let operation, operation.isRunning else { return }
      operation.isLong = true
    }
  }

  func report(_ line: String, of operation: Operation) {
    guard operation.step.reportsProgress else { return }
    operation.progress = line
  }

  func finishFirstStep(_ operation: Operation, _ outcome: FirstStepOutcome) {
    guard !operation.hasFinishedFirstStep else { return }
    operation.hasFinishedFirstStep = true
    for observer in observers {
      observer.value?.sourceControl(self, firstStepDidFinish: operation, outcome: outcome)
    }
  }

  func finish(_ operation: Operation, _ outcome: GitWriteFailure?) {
    operation.isRunning = false
    operation.longDelay.cancel()
    operation.partialToken?.markFinished(outcome)
    operations.removeAll { $0 === operation }
    finishFirstStep(operation, FirstStepOutcome(outcome))
    operation.autoFetch?.humanDidFinish()
    operation.autoFetch = nil
    switch outcome {
    case nil, .cancelled?, .notManaged?: break
    case let failure?: self.failure = Failure(kind: operation.kind, cause: .git(failure))
    }
    for observer in observers {
      observer.value?.sourceControl(self, operationDidFinish: operation.kind)
    }
  }
}
