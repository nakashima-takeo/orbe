import Foundation

/// 予定のきっかけ 1 つ分の予定。規則から計算した回に、保存してある変更を重ねる。
public struct TriggerPlan: Sendable {
  public let trigger: ScheduleTrigger
  /// 予定を評価し終えた時刻。この時刻までの回は、自動ではもう起動しない。
  public let evaluatedAt: Date
  private let calendar: JobCalendar
  private let localTimeZone: TimeZone
  /// 元の予定日時が、今の規則にもある変更。
  private var changes: [PlannedRun] = []

  /// `changes` には、このきっかけの回への変更だけを渡す。`localTimeZone` は、カレンダーにタイムゾーンの指定が無いときに使う。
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

  /// 起動日時を過ぎたかを判定する時刻。Mac の時計が戻っても、評価し終えた回を、先の予定とみなさない。
  public func baseline(at now: Date) -> Date { max(evaluatedAt, now) }

  /// 先の予定。起動日時の順に並ぶ。
  public func upcoming(at now: Date, through end: Date) -> [PlannedRun] {
    runs(after: baseline(at: now), through: end)
  }

  /// 起動日時を過ぎた、保留中の回。
  public func overdue(at now: Date) -> [PlannedRun] {
    changes.filter { $0.status == .held && $0.startsAt <= baseline(at: now) }
  }

  /// 元の予定日時で指した回。予定に無ければ nil。
  public func run(scheduledAt: Date) -> PlannedRun? {
    changes.first { $0.scheduledAt == scheduledAt }
      ?? (isScheduled(scheduledAt) ? PlannedRun(scheduledAt: scheduledAt) : nil)
  }

  /// 評価し終えた時刻より後、`now` 以前に起動日時の来た回のうち、起動する回（`planned`）と、操作でスキップした回（`skipped`）。
  /// 起動日時の順に並ぶ。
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

  /// 起動する実行の付帯情報。`scheduledAt` は、元の予定日時。
  public func payload(of run: PlannedRun) -> JSONValue {
    .object(["scheduledAt": .string(text(of: run.scheduledAt))])
  }

  /// 定義に書く日時と同じ形の、カレンダーのタイムゾーンの日時。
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
