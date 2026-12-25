import Foundation
import OrbeJobCore

/// 起動できるジョブの、予定のきっかけ。
struct ScheduledTrigger {
  let address: TriggerAddress
  let definition: JobDefinition
  let plan: TriggerPlan
}

/// 予定の一覧の 1 件。
struct ListedPlannedRun {
  let schedule: ScheduledTrigger
  let run: PlannedRun
}

/// 予定の一覧。起動日時の順に並ぶ。
struct PlannedRunList {
  let runs: [ListedPlannedRun]
  /// 件数の上限を超えたので、残りを省いた。
  let isTruncated: Bool

  /// 毎分の予定を長い期間について求めると、メインスレッドが止まるので、期間を広げながら、件数の上限を超えるまで求める。
  init(
    of schedules: [ScheduledTrigger], at time: Date, within period: TimeInterval, limit: Int
  ) {
    var found = Self.sorted(schedules) { $0.overdue(at: time) }
    var (start, span) = (time, TimeInterval(24 * 60 * 60))
    while found.count <= limit, start < time + period {
      let end = min(start + span, time + period)
      found += Self.sorted(schedules) { $0.upcoming(at: start, through: end) }
      (start, span) = (end, span * 2)
    }
    runs = Array(found.prefix(limit))
    isTruncated = found.count > limit
  }

  private static func sorted(
    _ schedules: [ScheduledTrigger], _ runs: (TriggerPlan) -> [PlannedRun]
  ) -> [ListedPlannedRun] {
    schedules.flatMap { schedule in
      runs(schedule.plan).map { ListedPlannedRun(schedule: schedule, run: $0) }
    }.sorted { $0.run.startsAt < $1.run.startsAt }
  }
}

/// 予定による起動。予定の計算と、起動する回の選び方は、`TriggerPlan` が持つ。
extension JobRunner {
  private static let day: TimeInterval = 24 * 60 * 60
  static let skipReason = "the planned run was skipped by an operation"

  /// 今の時刻を、DB に書ける精度に切り捨てたもの。DB は四捨五入で書くので、そのまま使うと、評価し終えた時刻が実際より先になり、直後の
  /// 予定が起動しないことがある。
  func currentTime() -> Date { now().truncatedToMillis }

  /// 待つ時間の上限を過ぎたものを失敗にしてから、時刻の来た起動を行う。
  func tick() {
    advance()
    guard phase == .ready, !isUnsaved, !isQuitting else { return }
    do { try launchDue(at: currentTime()) } catch {
      // DB が使えなくなったときは、`abandon` がすべてを止めている。
      guard phase == .ready else { return }
      NSLog("%@", "[jobs] failed to start due jobs, retrying: \(error)")
      retryLaunch()
    }
    syncWatching()
    armTimer()
  }

  private func retryLaunch() {
    guard cancelLaunchRetry == nil else { return }
    let retryAt = clock.now() + Self.saveRetryInterval
    cancelLaunchRetry = clock.schedule(retryAt, .main) { [weak self] in
      self?.cancelLaunchRetry = nil
      self?.tick()
    }
  }

  /// 時刻の来た予定と、待っているできごとで起動する。保存できなければ、誤りを投げる。
  func launchDue(at time: Date) throws {
    if nextEvaluation <= time { try evaluate(through: time) }
    if areEventTriggersOutdated { try loadEventTriggers() }
    try launchDueEvents(at: time)
    guard let cancel = cancelLaunchRetry else { return }
    cancel()
    cancelLaunchRetry = nil
    // やり直しを待つ間は、タイマーに起動の時刻を入れていない。
    // この後の操作が拒否されると、タイマーを張り直す機会が無い。
    armTimer()
  }

  /// 次に起動するか、監視コマンドを動かす時刻。
  func nextLaunch(after time: Date) -> Date {
    if areEventTriggersOutdated { return time }
    var next = min(nextEvaluation, nextEventLaunch(after: time) ?? .distantFuture)
    for trigger in eventTriggers.values {
      if let check = nextCheck(of: trigger, after: time) { next = min(next, check) }
    }
    return next
  }

  /// 時計が戻ると、待っているできごとと、やり直しの時刻が、先の時刻になる。
  func clockChanged() {
    let time = currentTime()
    for address in eventTriggers.keys {
      eventTriggers[address]?.state.clamp(to: time)
      eventTriggers[address]?.checkRetryAt = nil
    }
    armTimer()
  }

  /// `time` までに時刻の来た予定を起動し、評価し終えた時刻とともに保存する。保存できなければ、何も変えない。
  func evaluate(through time: Date) throws {
    let schedules = try schedules(of: store.jobs())
    let due = schedules.flatMap { schedule in
      schedule.plan.due(at: time).map { (schedule: schedule, planned: $0) }
    }.sorted { $0.planned.startsAt < $1.planned.startsAt }
    var next = runs
    var changes = JobStateChanges()
    for (schedule, planned) in due {
      let run = try run(for: planned, of: schedule)
      if planned.status == .skipped {
        next.dismiss(run, reason: Self.skipReason)
      } else {
        next.submitAutomatically(
          run, waitsForPreviousRun: schedule.plan.trigger.misfire.waitsForPreviousRun)
      }
      changes.runs.append(run)
    }
    for schedule in schedules where schedule.plan.evaluatedAt < time {
      changes.evaluations[schedule.address] = time
    }
    let started = try startAndSave(next, adding: changes)
    if isTimeZoneOutdated {
      isTimeZoneOutdated = false
      areEventTriggersOutdated = true
      NSTimeZone.resetSystemTimeZone()
      localTimeZone = readTimeZone()
      planNextEvaluation(after: time)
    } else {
      planNextEvaluation(of: schedules, after: time)
    }
    follow(started)
  }

  /// 評価より先に切り替えると、評価し終えた時刻から今までの間に、前のタイムゾーンには無かった予定が現れ、すぐに起動する。
  func timeZoneChanged() {
    isTimeZoneOutdated = true
    nextEvaluation = .distantPast
    tick()
  }

  /// 予定が変わった後に、次に評価する時刻を求め直す。求められなければ、すぐに評価し、失敗すれば時間をおいてやり直す。
  private func planNextEvaluation(after time: Date) {
    guard let schedules = try? schedules(of: store.jobs()) else {
      return nextEvaluation = .distantPast
    }
    planNextEvaluation(of: schedules, after: time)
  }

  /// 1 日の間に予定が無ければ、1 日後に求め直す。遠い予定のために、長い期間を計算しない。
  private func planNextEvaluation(of schedules: [ScheduledTrigger], after time: Date) {
    let limit = time + Self.day
    nextPlannedStart =
      schedules.compactMap { $0.plan.upcoming(at: time, through: limit).first?.startsAt }.min()
    nextEvaluation = nextPlannedStart ?? limit
  }

  /// 有効で、ワークスペースがあり、定義と、指定したカレンダーを読めるジョブの、予定のきっかけ。起動・一覧・操作は、すべてここから
  /// 始める。別に求めると、一覧に出ているのに起動しない回ができる。
  func schedules(of jobs: [StoredJob]) throws -> [ScheduledTrigger] {
    let calendars = try readableCalendars()
    return try jobs.flatMap { job -> [ScheduledTrigger] in
      guard job.isEnabled, hasWorkspace(job.key.workspace),
        let definition = try? job.definition.get()
      else { return [] }
      let evaluations = try store.evaluations(of: job.key)
      return schedules(
        of: definition, job.key, calendars, changes: try store.plannedRuns(of: job.key)
      ) { evaluations[$0] }
    }
  }

  /// `definition` を今登録したときの、予定のきっかけ。
  func schedules(
    of definition: JobDefinition, _ job: JobKey, asOf time: Date
  ) throws -> [ScheduledTrigger] {
    schedules(of: definition, job, try readableCalendars(), changes: [:]) { _ in time }
  }

  func readableCalendars() throws -> [String: JobCalendar] {
    Dictionary(
      uniqueKeysWithValues: try store.calendars().compactMap { stored in
        (try? stored.definition.get()).map { (stored.id, $0.calendar) }
      })
  }

  /// `evaluatedAt` は、きっかけの ID から、評価を終えた時刻を返す。
  private func schedules(
    of definition: JobDefinition, _ job: JobKey, _ calendars: [String: JobCalendar],
    changes: [PlannedRunKey: PlannedRun], evaluatedAt: (String) -> Date?
  ) -> [ScheduledTrigger] {
    definition.triggers.compactMap { trigger in
      guard case .schedule(let schedule) = trigger.source,
        let calendar = schedule.calendar.map({ calendars[$0] }) ?? JobCalendar(),
        let evaluatedAt = evaluatedAt(trigger.id)
      else { return nil }
      let address = TriggerAddress(job: job, trigger: trigger.id)
      return ScheduledTrigger(
        address: address, definition: definition,
        plan: TriggerPlan(
          schedule, calendar: calendar, localTimeZone: localTimeZone,
          changes: changes.filter { $0.key.trigger == address }.map(\.value),
          evaluatedAt: evaluatedAt))
    }
  }

  /// 予定の回で起動する実行。
  func run(for planned: PlannedRun, of schedule: ScheduledTrigger) throws -> JobRun {
    let id = UUID()
    let inputs = JobValues(
      params: try schedule.definition.resolveParams([:]), triggerID: schedule.address.trigger,
      triggerKind: .schedule, payload: schedule.plan.payload(of: planned),
      artifacts: try store.artifacts(of: id).path)
    return JobRun(
      id: id, workspace: schedule.address.job.workspace, definition: schedule.definition,
      inputs: inputs)
  }

  /// 今から `period` の間の予定。起動日時を過ぎた保留中の回も、解除できるように含む。
  func plannedRuns(
    in scope: JobScope, within period: TimeInterval, limit: Int
  ) throws -> PlannedRunList {
    PlannedRunList(
      of: try schedules(of: jobs(in: scope)), at: currentTime(), within: period, limit: limit)
  }
}

/// きっかけに関わる登録。`JobStore` を直接呼ぶと、ちょうど時刻の来ていた回が起動しないまま評価済みになり、
/// 次に評価する時刻と、できごとで起動するきっかけの表も、古いまま残る。
extension JobRunner {
  /// 検査を通らなければ、誤りをすべて並べた `JobDefinitionError` を投げる。
  func setJob(
    _ definition: JobDefinition, in workspace: UUID, basedOn version: Int?
  ) throws -> JobRegistration {
    try register { time in
      try requireWorkspace(workspace)
      let check = try check([definition], in: workspace)[0]
      guard check.issues.isEmpty else { throw JobDefinitionError(issues: check.issues) }
      let current = try store.job(JobKey(workspace: workspace, id: definition.id))
      let stopped = try stoppedTriggers(of: definition, replacing: current)
      return JobRegistration(
        version: try store.setJob(definition, in: workspace, basedOn: version, now: time),
        isEnabled: current?.isEnabled ?? true, stoppedTriggers: stopped, warnings: check.warnings)
    }
  }

  func setEnabled(_ isEnabled: Bool, _ job: JobKey) throws {
    try register { try store.setEnabled(isEnabled, job, now: $0) }
  }

  func setCalendar(_ definition: JobCalendarDefinition, basedOn version: Int?) throws -> Int {
    try register { try store.setCalendar(definition, basedOn: version, now: $0) }
  }

  /// 使っているジョブがあれば消さない。カレンダーが無くなると、使っていたジョブは、起動しないまま気づかれない。
  func deleteCalendar(_ id: String) throws -> Bool {
    try register { _ in
      try requireUnused("calendar", by: graph().users(ofCalendar: id))
      return try store.deleteCalendar(id)
    }
  }

  /// 評価と書き換えに、同じ時刻を使う。別に読むと、間に時刻の来た回が失われる。
  func register<T>(_ write: (Date) throws -> T) throws -> T {
    let time = currentTime()
    try prepareForOperation(at: time)
    let result = try write(time)
    planNextEvaluation(after: time)
    reloadEventTriggers()
    return result
  }

  /// 登録したものか、ワークスペースが変わった後に、きっかけの表を作り直す。できなければ、時間をおいてやり直す。
  func reloadEventTriggers() {
    guard phase == .ready else { return }
    areEventTriggersOutdated = true
    tick()
  }
}

extension Date {
  /// DB に書ける精度に切り捨てた日時。
  var truncatedToMillis: Date {
    let rounded = Date(millisSince1970: millisSince1970)
    return rounded <= self ? rounded : Date(millisSince1970: millisSince1970 - 1)
  }
}
