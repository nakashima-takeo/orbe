import Foundation

/// きっかけに届いたできごと。
public struct TriggerEvent: Equatable, Sendable {
  public let at: Date
  public let payload: JSONValue
  /// ジョブの前の実行が終わる前に起きた。
  public let isDuringRun: Bool
  /// 監視コマンドが見つけた変化で、ジョブ自身によるものかもしれない。
  public let mayBeOwnChange: Bool

  public init(at: Date, payload: JSONValue, isDuringRun: Bool, mayBeOwnChange: Bool = false) {
    self.at = at
    self.payload = payload
    self.isDuringRun = isDuringRun
    self.mayBeOwnChange = mayBeOwnChange
  }
}

/// できごとで起動するきっかけの、起動を絞る決まり。
public struct EventRules: Equatable, Sendable {
  public let trigger: JobTrigger
  public let source: EventSource
  let gate: EventGate
  let hours: EventHours
  /// 前の実行の間に起きたできごとでは、起動しない。
  public let skipsDuringRun: Bool

  /// 予定のきっかけと、カレンダーが `calendars` に無いきっかけでは nil。
  public init?(
    _ trigger: JobTrigger, of definition: JobDefinition, calendars: [String: JobCalendar],
    localTimeZone: TimeZone
  ) {
    guard case .event(let source, let gate) = trigger.source,
      let calendar = gate.calendar.map({ calendars[$0] }) ?? JobCalendar()
    else { return nil }
    self.trigger = trigger
    self.source = source
    self.gate = gate
    hours = EventHours(
      activeHours: gate.activeHours, calendar: calendar, localTimeZone: localTimeZone)
    skipsDuringRun = definition.concurrency == .skip
  }

  var debounce: TimeInterval { TimeInterval(gate.debounceSeconds ?? 0) }

  var cooldown: TimeInterval { TimeInterval(gate.cooldownSeconds ?? 0) }

  func matches(_ payload: JSONValue) throws(ExpressionValueError) -> Bool {
    guard let when = gate.when else { return true }
    return try when.evaluate(
      JobValues(triggerID: trigger.id, triggerKind: trigger.kind, payload: payload))
  }
}

extension EventSource {
  /// `workspace` のジョブのきっかけとして、`run` の終わりで起動するか。中断と見送りでは起動しない。
  public func isCompleted(by run: JobRun, in workspace: UUID) -> Bool {
    guard case .jobCompleted(let job, let watched, let condition) = self,
      run.job == JobKey(workspace: watched ?? workspace, id: job)
    else { return false }
    return switch run.status {
    case .succeeded: condition != .failed
    case .failed: condition != .succeeded
    case .planned, .held, .queued, .running, .waitingInput, .skipped, .cancelled: false
    }
  }
}

extension JobRun {
  /// 完了で起動する実行へ渡す付帯情報。
  public var completionPayload: JSONValue {
    .object([
      "job": .string(definition.id), "workspaceId": .string(workspace.uuidString),
      "runId": .string(id.uuidString), "status": .string(status.rawValue),
    ])
  }
}
