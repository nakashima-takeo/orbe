import Foundation

public struct StepRun: Equatable, Sendable {
  public enum State: Equatable, Sendable {
    case planned
    case queued(since: Date?)
    case running, waitingInput
    case ended(JobValues.StepResult)
    case cancelled(JobValues.StepResult?)
  }

  public enum Mark: String, Sendable {
    case hold, skip
    case succeed
  }

  public internal(set) var state: State
  public internal(set) var mark: Mark?
  public internal(set) var reason: String?
  public internal(set) var isForced: Bool
  public internal(set) var calledRun: UUID?

  public init(
    state: State = .planned, mark: Mark? = nil, reason: String? = nil, isForced: Bool = false,
    calledRun: UUID? = nil
  ) {
    self.state = state
    self.mark = mark
    self.reason = reason
    self.isForced = isForced
    self.calledRun = calledRun
  }

  public var status: JobRunStatus {
    switch state {
    case .planned: mark == .hold ? .held : .planned
    case .queued: .queued
    case .running: .running
    case .waitingInput: .waitingInput
    case .ended(let result):
      switch result.status {
      case .succeeded: .succeeded
      case .failed: .failed
      case .skipped: .skipped
      }
    case .cancelled: .cancelled
    }
  }
}

extension StepRun.State {
  var isQueued: Bool {
    if case .queued = self { true } else { false }
  }

  var isCancelled: Bool {
    if case .cancelled = self { true } else { false }
  }

  var isPending: Bool { self == .planned || isQueued }

  var isActive: Bool { self == .running || self == .waitingInput }

  var isEnded: Bool { !isPending && !isActive }

  public var result: JobValues.StepResult? {
    switch self {
    case .planned, .queued, .running, .waitingInput: nil
    case .ended(let result): result
    case .cancelled(let result): result
    }
  }
}

public struct JobRun: Equatable, Sendable {
  public enum Stage: Equatable, Sendable {
    case waiting(since: Date?)
    case begun
    case dismissed
    case expired
  }

  public let id: UUID
  public let workspace: UUID
  public let definition: JobDefinition
  public let caller: StepAddress?
  public let inputs: JobValues
  public internal(set) var stage: Stage
  public internal(set) var steps: [String: StepRun]
  public internal(set) var cancelRequested: Bool
  public internal(set) var reason: String?
  public private(set) var directory: String?
  public internal(set) var isCarriedOver: Bool

  public init(
    id: UUID, workspace: UUID, definition: JobDefinition, caller: StepAddress? = nil,
    inputs: JobValues, stage: Stage = .waiting(since: nil), steps: [String: StepRun] = [:],
    cancelRequested: Bool = false, reason: String? = nil, directory: String? = nil,
    isCarriedOver: Bool = false
  ) {
    self.id = id
    self.workspace = workspace
    self.definition = definition
    self.caller = caller
    self.inputs = inputs
    self.stage = stage
    self.steps = Dictionary(
      uniqueKeysWithValues: definition.steps.map { ($0.id, steps[$0.id] ?? StepRun()) })
    self.cancelRequested = cancelRequested
    self.reason = reason
    self.directory = directory
    self.isCarriedOver = isCarriedOver
  }

  public var job: JobKey { JobKey(workspace: workspace, id: definition.id) }

  public var isEnded: Bool { steps.values.allSatisfy(\.state.isEnded) }

  public var hasActiveSteps: Bool { steps.values.contains { $0.state.isActive } }

  var isWaiting: Bool {
    if case .waiting = stage { true } else { false }
  }

  public var status: JobRunStatus {
    switch stage {
    case .dismissed: return .skipped
    case .expired: return .failed
    case .waiting, .begun: break
    }
    let statuses = Set(steps.values.map(\.status))
    if isEnded {
      if statuses.contains(.cancelled) { return .cancelled }
      return failedSteps.isEmpty ? .succeeded : .failed
    }
    if isWaiting { return .queued }
    if statuses.contains(.waitingInput) { return .waitingInput }
    return statuses.contains(.running) || statuses.contains(.queued) ? .running : .held
  }

  public var values: JobValues {
    var values = inputs
    values.steps = steps.compactMapValues { step in
      guard case .ended(let result) = step.state else { return nil }
      return result
    }
    return values
  }

  var failedSteps: [String] {
    definition.steps.filter { !$0.allowFailure && self[$0.id].status == .failed }.map(\.id)
  }

  subscript(id: String) -> StepRun {
    get {
      guard let step = steps[id] else { preconditionFailure("定義に無いステップ: \(id)") }
      return step
    }
    set { steps[id] = newValue }
  }
}

extension JobRun {
  public mutating func setDirectory(_ path: String) {
    precondition(directory == nil, "ステップを動かすフォルダは決まっている")
    directory = path
  }

  public mutating func setWaitingInput(_ isWaitingInput: Bool, _ id: String) {
    precondition(self[id].state.isActive, "動いていないステップ")
    self[id].state = isWaitingInput ? .waitingInput : .running
  }

  public mutating func finish(
    _ id: String, _ result: JobValues.StepResult, reason: String? = nil
  ) {
    record(id, result, reason: reason)
    settle()
  }

  public mutating func finish(_ ids: [String], _ result: JobValues.StepResult, reason: String) {
    for id in ids { record(id, result, reason: reason) }
    settle()
  }

  mutating func record(_ id: String, _ result: JobValues.StepResult, reason: String?) {
    precondition(self[id].state.isActive, "動いていないステップ")
    precondition(result.status != .skipped, "動いたステップの結果は、成功か失敗")
    let isStopped = cancelRequested && result.status == .failed
    self[id].state = isStopped ? .cancelled(result) : .ended(result)
    self[id].reason = reason
  }

  public mutating func dismiss(reason: String) {
    precondition(isWaiting && steps.values.allSatisfy(\.state.isPending), "始まっていない実行だけを見送れる")
    stage = .dismissed
    self.reason = reason
    for id in steps.keys { self[id].state = .ended(.init(status: .skipped)) }
  }

  mutating func begin() {
    stage = .begun
    settle()
  }

  mutating func start(_ id: String) {
    precondition(self[id].state.isQueued, "始める番の来ていないステップ")
    self[id].state = .running
  }

  mutating func expire(_ step: String?, reason: String) {
    if let step {
      self[step].state = .ended(.init(status: .failed))
      self[step].reason = reason
    } else {
      stage = .expired
      self.reason = reason
      cancelPendingSteps()
    }
  }

  mutating func cancelPendingSteps() {
    for (id, step) in steps where step.state.isPending { self[id].state = .cancelled(nil) }
  }

  mutating func settle() {
    guard stage == .begun else { return }
    for step in definition.stepsInDependencyOrder where self[step.id].state == .planned {
      advance(step)
    }
  }

  private mutating func advance(_ step: JobStep) {
    switch turn(of: step) {
    case .notYet: return
    case .never: self[step.id].state = .ended(.init(status: .skipped))
    case .cancelled: self[step.id].state = .cancelled(nil)
    case .ready:
      switch self[step.id].mark {
      case .hold: return
      case .skip: self[step.id].state = .ended(.init(status: .skipped))
      case .succeed, nil: evaluateCondition(of: step)
      }
    }
  }

  private mutating func evaluateCondition(of step: JobStep) {
    do {
      if let condition = step.when, !(try condition.evaluate(values)) {
        self[step.id].state = .ended(.init(status: .skipped))
      } else if self[step.id].mark == .succeed {
        self[step.id].state = .ended(.init(status: .succeeded))
        self[step.id].isForced = true
      } else {
        self[step.id].state = .queued(since: nil)
      }
    } catch {
      self[step.id].state = .ended(.init(status: .failed))
      self[step.id].reason = "when: \(error.reason)"
    }
  }

  enum Turn {
    case notYet, ready
    case never
    case cancelled
  }

  func turn(of step: JobStep) -> Turn {
    let states = step.dependsOn.map { self[$0].state }
    let matching = states.filter(step.on.accepts)
    if step.join == .any, !matching.isEmpty { return .ready }
    guard states.allSatisfy(\.isEnded) else { return .notYet }
    if states.contains(where: \.isCancelled) { return .cancelled }
    switch step.join {
    case .all: return matching.count == states.count ? .ready : .never
    case .any: return .never
    case .allSettled: return .ready
    }
  }
}

extension CompletionCondition {
  func accepts(_ state: StepRun.State) -> Bool {
    guard case .ended(let result) = state else { return false }
    return switch self {
    case .succeeded: result.status == .succeeded
    case .failed: result.status == .failed
    case .any: result.status != .skipped
    }
  }
}
