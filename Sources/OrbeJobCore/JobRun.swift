import Foundation

/// 実行の中の、1 つのステップの状態。
public struct StepRun: Equatable, Sendable {
  public enum State: Equatable, Sendable {
    case planned
    /// リソースの空きを待っている。`since` は待ち始めた時刻で、最初に空きを調べるまでは nil。
    case queued(since: Date?)
    case running, waitingInput
    case ended(JobValues.StepResult)
    /// 終わる前に、実行が中断された。値は、動いていたステップが止まるまでの結果で、始まる前のステップなら nil。
    case cancelled(JobValues.StepResult?)
  }

  /// 始まる前のステップに付ける指定。始める番が来たときに効く。
  public enum Mark: String, Sendable {
    case hold, skip
    /// 動かさずに成功とみなす。
    case succeed
  }

  public internal(set) var state: State
  public internal(set) var mark: Mark?
  /// 失敗か中断の理由。成功したステップでは、出力が欠けている可能性があること。
  public internal(set) var reason: String?
  /// 操作で成功とみなした（強制正常）。履歴で、「成功した」と「成功とみなした」を見分けるために持つ。
  public internal(set) var isForced: Bool
  /// `subjob` で呼ばれた実行。ステップが始まる前に値が入っていれば、新しく呼ばずに、その実行を続きから動かす。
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

  /// まだ始まっていない。
  var isPending: Bool { self == .planned || isQueued }

  /// 動いている。確認待ちも含む。
  var isActive: Bool { self == .running || self == .waitingInput }

  var isEnded: Bool { !isPending && !isActive }

  /// 終わったか、中断で止まったときの結果。
  public var result: JobValues.StepResult? {
    switch self {
    case .planned, .queued, .running, .waitingInput: nil
    case .ended(let result): result
    case .cancelled(let result): result
    }
  }
}

/// ジョブの 1 回の実行。
public struct JobRun: Equatable, Sendable {
  public enum Stage: Equatable, Sendable {
    /// 前の実行の終わりか、リソースの空きを待っている。`since` の意味は、ステップの `queued` と同じ。
    case waiting(since: Date?)
    case begun
    /// 起動を見送った。前の実行が終わっていないか、予定の回を操作でスキップした。
    case dismissed
    /// 始まらないまま、待つ時間の上限を過ぎた。
    case expired
  }

  public let id: UUID
  public let workspace: UUID
  /// 起動したときの定義。登録した定義を後から変えても、この実行には影響しない。
  public let definition: JobDefinition
  /// この実行を `subjob` で呼んだステップ。
  public let caller: StepAddress?
  /// 起動したときの値。ステップの結果は含まない。
  public let inputs: JobValues
  public internal(set) var stage: Stage
  public internal(set) var steps: [String: StepRun]
  /// 中断を求めた。動いているステップが止まるまでは、終わらない。
  public internal(set) var cancelRequested: Bool
  /// 見送り・中断・待ちの打ち切りの理由。強制正常ややり直しの後も、中断のままのステップがある間は残す。
  public internal(set) var reason: String?
  /// ステップを動かすフォルダ。最初のステップを始めるときに決まり、やり直しでも変わらない。
  public private(set) var directory: String?
  /// 始まる前か、ステップの間で待っているときに、Orbe の終了をまたいだ。
  public internal(set) var isCarriedOver: Bool

  /// `steps` に無いステップは、始まる前の状態になる。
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

  /// 動いているステップがある。確認待ちのステップも含む。
  public var hasActiveSteps: Bool { steps.values.contains { $0.state.isActive } }

  var isWaiting: Bool {
    if case .waiting = stage { true } else { false }
  }

  /// ステップの状態から求める。別に持つと、食い違いが起きる。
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

  /// 条件式と `{{...}}` に当てはめる、今の値。
  public var values: JobValues {
    var values = inputs
    values.steps = steps.compactMapValues { step in
      guard case .ended(let result) = step.state else { return nil }
      return result
    }
    return values
  }

  /// 失敗を実行全体の失敗に数えるステップのうち、失敗したもの。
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

  /// 動いているステップが確認待ちになったこと、または確認待ちから戻ったことを伝える。
  public mutating func setWaitingInput(_ isWaitingInput: Bool, _ id: String) {
    precondition(self[id].state.isActive, "動いていないステップ")
    self[id].state = isWaitingInput ? .waitingInput : .running
  }

  /// 動いているステップが終わったことを伝える。中断を求めた後の失敗は、止めたために起きたものとみなし、中断にする。
  /// `result` は、成功か失敗だけ。`skipped` を渡すと異常終了する。
  /// `subjob` のステップは呼ばれた実行と一緒に終わるので、ここで伝えるのは呼べなかったときだけ。打ち切るときは、呼ばれた実行を中断する。
  public mutating func finish(
    _ id: String, _ result: JobValues.StepResult, reason: String? = nil
  ) {
    record(id, result, reason: reason)
    settle()
  }

  /// `ids` が、同じ結果で同時に終わったことを伝える。
  public mutating func finish(_ ids: [String], _ result: JobValues.StepResult, reason: String) {
    for id in ids { record(id, result, reason: reason) }
    settle()
  }

  /// 結果を記録するだけの `finish`。複数のステップが同時に終わったときは、すべて記録してから `settle` を呼ぶ。1 つずつ進めると、
  /// 後続の `when` の結果が、記録した順で変わる。
  mutating func record(_ id: String, _ result: JobValues.StepResult, reason: String?) {
    precondition(self[id].state.isActive, "動いていないステップ")
    precondition(result.status != .skipped, "動いたステップの結果は、成功か失敗")
    let isStopped = cancelRequested && result.status == .failed
    self[id].state = isStopped ? .cancelled(result) : .ended(result)
    self[id].reason = reason
  }

  /// 起動を見送った実行にする。見送れるのは、どのステップも終わっていない、始まる前の実行だけ。途中からやり直した実行のように、終わった
  /// ステップがあると異常終了する。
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

  /// 待つ時間の上限を過ぎた。`step` が nil なら、始まる前の実行。後続へ進むには、`record` と同じく `settle` を呼ぶ。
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

  /// 先行ステップの終わり方と指定から決まる変化を、すべて進める。`when` が参照するのは先行ステップだけなので、依存の順に調べれば 1 回で
  /// 済み、これから決まる状態を「無い」とみなして評価することも無い。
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
    /// 先行ステップがすべて終わり、始める条件に合わない。
    case never
    /// 中断されたままの先行ステップがある。
    case cancelled
  }

  /// 先行ステップから見て、始める番が来たか。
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
