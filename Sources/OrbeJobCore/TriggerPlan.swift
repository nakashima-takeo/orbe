import Foundation

public struct TriggerPlan: Sendable {
  public let trigger: ScheduleTrigger
  public let evaluatedAt: Date
  private let calendar: JobCalendar
  private let localTimeZone: TimeZone
  private var changes: [PlannedRun] = []

  public init(
    _ trigger: ScheduleTrigger, calendar: JobCalendar, localTimeZone: TimeZone,
    changes: [PlannedRun], evaluatedAt: Date
  ) {
    self.trigger = trigger
    self.evaluatedAt = evaluatedAt
    self.calendar = calendar
    self.localTimeZone = localTimeZone
    self.changes = changes.filter { isScheduled($0.scheduledAt) }
  }

  public func baseline(at now: Date) -> Date { max(evaluatedAt, now) }

  public func upcoming(at now: Date, through end: Date) -> [PlannedRun] {
    runs(after: baseline(at: now), through: end)
  }

  public func nextStart(at now: Date, within period: TimeInterval) -> Date? {
    let end = now + period
    var (start, span) = (baseline(at: now), TimeInterval(24 * 60 * 60))
    while start < end {
      let limit = min(start + span, end)
      if let next = runs(after: start, through: limit).first(where: { $0.status == .planned }) {
        return next.startsAt
      }
      (start, span) = (limit, span * 2)
    }
    return nil
  }

  public func overdue(at now: Date) -> [PlannedRun] {
    changes.filter { $0.status == .held && $0.startsAt <= baseline(at: now) }
  }

  public func run(scheduledAt: Date) -> PlannedRun? {
    changes.first { $0.scheduledAt == scheduledAt }
      ?? (isScheduled(scheduledAt) ? PlannedRun(scheduledAt: scheduledAt) : nil)
  }

  public func due(at now: Date) -> [PlannedRun] {
    let due = runs(after: evaluatedAt, through: now)
    let unchanged = due.filter { !$0.isChanged }.map(\.startsAt)
    let starts = Set(trigger.misfire.starts(due: unchanged, now: now))
    return due.filter { run in
      switch run.status {
      case .planned where run.isChanged:
        !trigger.misfire.starts(due: [run.startsAt], now: now).isEmpty
      case .planned: starts.contains(run.startsAt)
      case .skipped: true
      case .held, .started: false
      }
    }
  }

  public func payload(of run: PlannedRun) -> JSONValue {
    .object(["scheduledAt": .string(text(of: run.scheduledAt))])
  }

  public func text(of date: Date) -> String {
    date.formatted(
      Date.ISO8601FormatStyle(
        timeZoneSeparator: .colon, timeZone: calendar.timeZone ?? localTimeZone))
  }

  private func runs(after start: Date, through end: Date) -> [PlannedRun] {
    let changed = Set(changes.map(\.scheduledAt))
    let unchanged = occurrences(after: start, through: end).filter { !changed.contains($0) }
      .map { PlannedRun(scheduledAt: $0) }
    return (unchanged + changes.filter { start < $0.startsAt && $0.startsAt <= end })
      .sorted { ($0.startsAt, $0.scheduledAt) < ($1.startsAt, $1.scheduledAt) }
  }

  private func isScheduled(_ date: Date) -> Bool {
    occurrences(after: date.addingTimeInterval(-1), through: date).contains(date)
  }

  private func occurrences(after start: Date, through end: Date) -> [Date] {
    trigger.schedule.occurrences(
      after: start, through: end, calendar: calendar, localTimeZone: localTimeZone)
  }
}
