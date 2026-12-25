import Foundation

public struct JobTrigger: Equatable, Sendable {
  public let id: String
  public let source: Source

  public enum Source: Equatable, Sendable {
    case schedule(ScheduleTrigger)
    case event(EventSource, EventGate)
  }

  public var kind: TriggerKind {
    switch source {
    case .schedule: .schedule
    case .event(let source, _): source.kind
    }
  }

  static func read(_ fields: FieldReader) -> JobTrigger? {
    let id = fields.required("id")?.identifier()
    let source = fields.kind([
      TriggerKind.schedule.rawValue: { ScheduleTrigger.read($0).map(Source.schedule) },
      TriggerKind.watchCommand.rawValue: { event($0, EventSource.readWatchCommand) },
      TriggerKind.customEvent.rawValue: { event($0, EventSource.readCustomEvent) },
      TriggerKind.jobCompleted.rawValue: { event($0, EventSource.readJobCompleted) },
    ])
    guard let id, let source else { return nil }
    return JobTrigger(id: id, source: source)
  }

  private static func event(
    _ fields: FieldReader, _ read: (FieldReader) -> EventSource?
  ) -> Source? {
    let source = read(fields)
    let gate = EventGate.read(fields)
    return source.map { .event($0, gate) }
  }
}

public struct ScheduleTrigger: Equatable, Sendable {
  /// カレンダーの ID。nil なら毎日が営業日。
  public let calendar: String?
  public let schedule: JobSchedule
  public let misfire: MisfirePolicy

  static func read(_ fields: FieldReader) -> ScheduleTrigger? {
    let calendar = fields.optional("calendar")
    let calendarID = calendar?.identifier()
    let schedule = fields.required("rule")?.object {
      JobSchedule.read($0, hasCalendar: calendar != nil)
    }
    let misfire = fields.optional("misfire")?.object(MisfirePolicy.read) ?? .coalesceLatest
    return schedule.map { ScheduleTrigger(calendar: calendarID, schedule: $0, misfire: misfire) }
  }
}

extension MisfirePolicy {
  static func read(_ fields: FieldReader) -> MisfirePolicy? {
    fields.kind([
      "skip": { _ in .skip },
      "coalesceLatest": { _ in .coalesceLatest },
      "within": { $0.required("seconds")?.seconds().map { .within(seconds: $0) } },
      "catchUpAll": { _ in .catchUpAll },
    ])
  }
}

extension JobSchedule {
  static func read(_ fields: FieldReader, hasCalendar: Bool) -> JobSchedule? {
    let rule: Rule? = fields.kind([
      "everyBusinessDay": { businessDays(.every, $0, hasCalendar) },
      "nthBusinessDay": { fields in
        let nth = fields.required("nth")?.integer(in: dayNumbers)
        return businessDays(nth.map { .nth($0) }, fields, hasCalendar)
      },
      "lastBusinessDay": { businessDays(.last, $0, hasCalendar) },
      "weekly": { fields in
        let weekdays = fields.required("weekdays")?.nonEmpty()?.set { $0.weekday() }
        let times = times(fields)
        let policy = closedDayPolicy(fields, hasCalendar)
        guard let weekdays, let times else { return nil }
        return .dates(.weekly(weekdays, at: times), onClosedDay: policy)
      },
      "monthly": { fields in
        let days = fields.required("days")?.nonEmpty()?.set { $0.integer(in: dayNumbers) }
        let times = times(fields)
        let policy = closedDayPolicy(fields, hasCalendar)
        guard let days, let times else { return nil }
        return .dates(.monthly(days: days, at: times), onClosedDay: policy)
      },
      "cron": { fields in
        let cron = fields.required("expression")?.cron()
        let policy = closedDayPolicy(fields, hasCalendar)
        return cron.map { .dates(.cron($0), onClosedDay: policy) }
      },
      "interval": { fields in
        let minutes = fields.required("minutes")?.integer(in: intervals)
        let origin = fields.required("from")?.instant()
        let policy = closedDayPolicy(fields, hasCalendar)
        guard let minutes, let origin else { return nil }
        return .interval(minutes: minutes, from: origin, onClosedDay: policy)
      },
    ])
    guard let rule else { return nil }
    do { return try JobSchedule(rule) } catch {
      switch error {
      case .shiftedIntervalNotWholeDays:
        fields.log.report(
          JSONCursor.join(fields.place, "onClosedDay"),
          "an interval can move to another business day only when minutes is a multiple of 1440")
      case .noTimes, .noWeekdays, .noDaysOfMonth, .dayOfMonthOutOfRange, .businessDayOutOfRange,
        .intervalOutOfRange:
        preconditionFailure("空の並びと範囲外の値は、読むときに受け付けない")
      }
      return nil
    }
  }

  private static func times(_ fields: FieldReader) -> Set<TimeOfDay>? {
    fields.required("at")?.nonEmpty()?.set { $0.timeOfDay() }
  }

  private static func businessDays(
    _ days: BusinessDays?, _ fields: FieldReader, _ hasCalendar: Bool
  ) -> Rule? {
    if !hasCalendar {
      fields.log.report(
        JSONCursor.join(fields.place, "kind"),
        "needs calendar (without one, every day is a business day)")
    }
    let times = times(fields)
    guard let days, let times else { return nil }
    return .businessDays(days, at: times)
  }

  private static func closedDayPolicy(
    _ fields: FieldReader, _ hasCalendar: Bool
  ) -> ClosedDayPolicy {
    guard let given = fields.optional("onClosedDay") else { return .skip }
    if !hasCalendar { fields.log.report(given.place, "has no effect without calendar") }
    return given.choice() ?? .skip
  }
}

/// 予定以外のきっかけ。
public enum EventSource: Equatable, Sendable {
  case watchCommand(CommandLineSpec, intervalSeconds: Int, timeoutSeconds: Int, on: WatchCondition)
  case customEvent(String)
  /// `workspace` が nil なら、このジョブと同じワークスペース。
  case jobCompleted(job: String, workspace: UUID?, on: CompletionCondition)

  public enum WatchCondition: String, CaseIterable, Sendable {
    /// 成功したときの出力が、前回成功したときの出力と違う。
    case outputChanged
    /// 前回が失敗か今回が初回で、成功した。
    case succeeded
  }

  /// 監視コマンドを動かす間隔の下限。
  public static let shortestWatchInterval = 10
  public static let defaultWatchTimeoutSeconds = 10 * 60

  var kind: TriggerKind {
    switch self {
    case .watchCommand: .watchCommand
    case .customEvent: .customEvent
    case .jobCompleted: .jobCompleted
    }
  }

  fileprivate static func readWatchCommand(_ fields: FieldReader) -> EventSource? {
    let line = CommandLineSpec.read(fields)
    let interval = fields.required("intervalSeconds")?.seconds(from: shortestWatchInterval)
    // 応答しなくなったコマンドで、監視が止まったままにならないようにする。
    let timeout = fields.optional("timeoutSeconds")?.seconds() ?? defaultWatchTimeoutSeconds
    let on = fields.required("on")?.choice(WatchCondition.self)
    guard let line, let interval, let on else { return nil }
    return .watchCommand(line, intervalSeconds: interval, timeoutSeconds: timeout, on: on)
  }

  fileprivate static func readCustomEvent(_ fields: FieldReader) -> EventSource? {
    guard let field = fields.required("event"), let event = field.string() else { return nil }
    if let issue = eventNameIssue(event) { return field.fail(issue) }
    return .customEvent(event)
  }

  /// イベントの名前に使えなければ、使える文字の説明。
  /// 使えない名前で送ると、受け取るきっかけが無いだけに見えて、誤りに気づけない。
  public static func eventNameIssue(_ event: String) -> String? { identifierIssue(event) }

  fileprivate static func readJobCompleted(_ fields: FieldReader) -> EventSource? {
    let job = fields.required("job")?.identifier()
    let workspace = fields.optional("workspaceId")?.uuid()
    let on = fields.optional("on")?.choice(CompletionCondition.self) ?? .succeeded
    return job.map { .jobCompleted(job: $0, workspace: workspace, on: on) }
  }
}

/// 予定以外のきっかけに共通の、起動を絞る条件。
public struct EventGate: Equatable, Sendable {
  /// カレンダーの ID。休業日には起動しない。
  public let calendar: String?
  public let activeHours: ActiveHours?
  public let debounceSeconds: Int?
  public let cooldownSeconds: Int?
  /// 参照できるのは `trigger` の値だけ。
  public let when: JobExpression?

  /// `from` 以後、`to` より前。`from` が `to` より遅ければ、日をまたぐ。
  public struct ActiveHours: Equatable, Sendable {
    public let from: TimeOfDay
    public let to: TimeOfDay

    static func read(_ fields: FieldReader) -> ActiveHours? {
      let from = fields.required("from")?.timeOfDay()
      let to = fields.required("to")
      let end = to?.timeOfDay()
      guard let from, let end else { return nil }
      return from == end ? to?.fail("must differ from from") : ActiveHours(from: from, to: end)
    }
  }

  static func read(_ fields: FieldReader) -> EventGate {
    let when = fields.optional("when")
    let condition = when?.condition()
    if let when, let condition, !condition.references.allSatisfy(\.isTrigger) {
      fields.log.report(when.place, "can use only trigger.id, trigger.kind and trigger.payload")
    }
    return EventGate(
      calendar: fields.optional("calendar")?.identifier(),
      activeHours: fields.optional("activeHours")?.object(ActiveHours.read),
      debounceSeconds: fields.optional("debounceSeconds")?.seconds(),
      cooldownSeconds: fields.optional("cooldownSeconds")?.seconds(), when: condition)
  }
}

extension JobReference {
  fileprivate var isTrigger: Bool {
    switch self {
    case .triggerID, .triggerKind, .payload: true
    case .step, .param, .artifacts: false
    }
  }
}

extension JSONCursor {
  fileprivate func uuid() -> UUID? {
    guard let text = string() else { return nil }
    return UUID(uuidString: text) ?? fail("not a workspace id (a UUID)")
  }

  fileprivate func cron() -> CronExpression? {
    guard let text = string() else { return nil }
    do { return try CronExpression(text) } catch {
      switch error {
      case .fieldCount: return fail("must have 5 fields: minute hour day month weekday")
      case .invalidField(let field, let part):
        return fail("\"\(part)\" is not a valid \(field) field")
      case .dayAndWeekday: return fail("either the day field or the weekday field must be *")
      case .neverMatches: return fail("never matches")
      }
    }
  }
}
