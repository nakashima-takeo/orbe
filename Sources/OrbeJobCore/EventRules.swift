import Foundation

public struct TriggerEvent: Equatable, Sendable {
  public let at: Date
  public let payload: JSONValue
  public let isDuringRun: Bool
  public let mayBeOwnChange: Bool

  public init(at: Date, payload: JSONValue, isDuringRun: Bool, mayBeOwnChange: Bool = false) {
    self.at = at
    self.payload = payload
    self.isDuringRun = isDuringRun
    self.mayBeOwnChange = mayBeOwnChange
  }
}

public struct EventRules: Equatable, Sendable {
  public let trigger: JobTrigger
  public let source: EventSource
  let gate: EventGate
  let hours: EventHours
  public let skipsDuringRun: Bool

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
  public var completionPayload: JSONValue {
    .object([
      "job": .string(definition.id), "workspaceId": .string(workspace.uuidString),
      "runId": .string(id.uuidString), "status": .string(status.rawValue),
    ])
  }
}
