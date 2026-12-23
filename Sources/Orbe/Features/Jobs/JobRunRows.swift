import Foundation
import OrbeJobCore

/// `runs` の 1 行。
struct RunRow {
  let id: UUID
  let job: JobKey
  let caller: StepAddress?
  let status: JobRunStatus
  let acceptedAt: Date
  let startedAt: Date?
  let endedAt: Date?
  let stage: String
  let waitingSince: Date?
  let cancelRequested: Bool
  let reason: String?
  let triggerID: String
  let triggerKind: String
  let payload: String?
  let params: String
  let definition: String
  let directory: String?
  let isCarriedOver: Bool

  func run(steps: [StepRow], artifacts: String) throws(UnreadableContent) -> JobRun {
    let definition: JobDefinition
    do { definition = try JobDefinition(json: Data(self.definition.utf8)) } catch {
      throw UnreadableContent(error)
    }
    guard let kind = TriggerKind(rawValue: triggerKind),
      let stage = JobRun.Stage(name: stage, waitingSince: waitingSince)
    else { throw UnreadableContent(reason: "unknown trigger kind or stage") }
    var restored: [String: StepRun] = [:]
    for step in steps { restored[step.id] = try step.run() }
    let inputs = JobValues(
      params: try JobDatabase.decode(params: params), triggerID: triggerID, triggerKind: kind,
      payload: try payload.map(JSONValue.init(text:)), artifacts: artifacts)
    return JobRun(
      id: id, workspace: job.workspace, definition: definition, caller: caller, inputs: inputs,
      stage: stage, steps: restored, cancelRequested: cancelRequested, reason: reason,
      directory: directory, isCarriedOver: isCarriedOver)
  }
}

/// `step_runs` の 1 行と、結果の指す `step_attempts` の値。
struct StepRow {
  let id: String
  let state: String
  let queuedSince: Date?
  let outcome: String?
  let mark: String?
  let isForced: Bool
  let reason: String?
  let calledRun: UUID?
  let exitCode: Int?
  let output: String?
  let json: String?

  func run() throws(UnreadableContent) -> StepRun {
    var result: JobValues.StepResult?
    if let status = outcome.flatMap(StepOutcome.init(rawValue:)) {
      result = .init(
        status: status, exitCode: exitCode, output: output,
        json: try json.map(JSONValue.init(text:)))
    }
    guard
      let state = StepRun.State(
        StepRunColumns(name: state, queuedSince: queuedSince, result: result))
    else { throw UnreadableContent(reason: "unknown state of step \"\(id)\"") }
    return StepRun(
      state: state, mark: mark.flatMap(StepRun.Mark.init(rawValue:)), reason: reason,
      isForced: isForced, calledRun: calledRun)
  }
}

/// `StepRun.State` を、列に分けたもの。
struct StepRunColumns {
  let name: String
  var queuedSince: Date?
  var result: JobValues.StepResult?
}

extension StepRunColumns {
  init(_ state: StepRun.State) {
    switch state {
    case .planned: self.init(name: "planned")
    case .queued(let since): self.init(name: "queued", queuedSince: since)
    case .running: self.init(name: "running")
    case .waitingInput: self.init(name: "waitingInput")
    case .ended(let result): self.init(name: "ended", result: result)
    case .cancelled(let result): self.init(name: "cancelled", result: result)
    }
  }
}

extension StepRun.State {
  fileprivate init?(_ columns: StepRunColumns) {
    switch (columns.name, columns.result) {
    case ("planned", _): self = .planned
    case ("queued", _): self = .queued(since: columns.queuedSince)
    case ("running", _): self = .running
    case ("waitingInput", _): self = .waitingInput
    case ("ended", let result?): self = .ended(result)
    case ("cancelled", let result): self = .cancelled(result)
    default: return nil
    }
  }
}

extension JobRun.Stage {
  var name: String {
    switch self {
    case .waiting: "waiting"
    case .begun: "begun"
    case .dismissed: "dismissed"
    case .expired: "expired"
    }
  }

  fileprivate init?(name: String, waitingSince: Date?) {
    switch name {
    case "waiting": self = .waiting(since: waitingSince)
    case "begun": self = .begun
    case "dismissed": self = .dismissed
    case "expired": self = .expired
    default: return nil
    }
  }
}

extension JSONValue {
  init(text: String) throws(UnreadableContent) {
    do { self = try JSONValue(json: Data(text.utf8)) } catch {
      throw UnreadableContent(reason: error.reason)
    }
  }
}

extension JobDatabase {
  /// パラメータの値は、1 つずつ JSON の文字列にして入れる。値そのものを 1 つのオブジェクトに入れると、入れ子が 1 段増え、
  /// 上限まで入れ子にした値を読み戻せない。
  static func encode(params: [String: JSONValue]) throws -> String {
    try json(params.mapValues(json))
  }

  static func decode(params: String) throws(UnreadableContent) -> [String: JSONValue] {
    guard case .object(let fields) = try JSONValue(text: params) else {
      throw UnreadableContent(reason: "params are not an object")
    }
    var values: [String: JSONValue] = [:]
    for (name, field) in fields {
      guard case .string(let text) = field else {
        throw UnreadableContent(reason: "param \"\(name)\" is not JSON text")
      }
      values[name] = try JSONValue(text: text)
    }
    return values
  }
}
