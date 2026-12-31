import Foundation
import OrbeJobCore
import os

struct ScheduledTrigger {
  let address: TriggerAddress
  let definition: JobDefinition
  let plan: TriggerPlan
}

struct ListedPlannedRun {
  let schedule: ScheduledTrigger
  let run: PlannedRun
}

struct PlannedRunList {
  let runs: [ListedPlannedRun]
  let isTruncated: Bool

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

extension JobRunner {
  private static let day: TimeInterval = 24 * 60 * 60
  static let skipReason = "the planned run was skipped by an operation"

  func currentTime() -> Date { now().truncatedToMillis }

  func tick() {
    advance()
    guard phase == .ready, !isUnsaved, startsWork else { return }
    do { try launchDue(at: currentTime()) } catch {
      guard phase == .ready else { return }
      Log.jobs.warning(
        """
        failed to start due jobs, retrying: \(Log.errorSummary(error), privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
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

  func launchDue(at time: Date) throws {
    if nextEvaluation <= time { try evaluate(through: time) }
    if areEventTriggersOutdated { try loadEventTriggers() }
    try launchDueEvents(at: time)
    guard let cancel = cancelLaunchRetry else { return }
    cancel()
    cancelLaunchRetry = nil
    armTimer()
  }

  func nextLaunch(after time: Date) -> Date {
    if areEventTriggersOutdated { return time }
    var next = min(nextEvaluation, nextEventLaunch(after: time) ?? .distantFuture)
    for trigger in eventTriggers.values {
      if let check = nextCheck(of: trigger, after: time) { next = min(next, check) }
    }
    return next
  }

  func clockChanged() {
    let time = currentTime()
    for address in eventTriggers.keys {
      eventTriggers[address]?.state.clamp(to: time)
      eventTriggers[address]?.checkRetryAt = nil
    }
    armTimer()
  }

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

  func timeZoneChanged() {
    isTimeZoneOutdated = true
    nextEvaluation = .distantPast
    tick()
  }

  private func planNextEvaluation(after time: Date) {
    guard let schedules = try? schedules(of: store.jobs()) else {
      return nextEvaluation = .distantPast
    }
    planNextEvaluation(of: schedules, after: time)
  }

  private func planNextEvaluation(of schedules: [ScheduledTrigger], after time: Date) {
    let limit = time + Self.day
    nextEvaluation =
      schedules.compactMap { $0.plan.upcoming(at: time, through: limit).first?.startsAt }.min()
      ?? limit
  }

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

  func plannedRuns(
    in scope: JobScope, within period: TimeInterval, limit: Int
  ) throws -> PlannedRunList {
    PlannedRunList(
      of: try schedules(of: jobs(in: scope)), at: currentTime(), within: period, limit: limit)
  }
}

extension JobRunner {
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

  func deleteCalendar(_ id: String) throws -> Bool {
    try register { _ in
      try requireUnused("calendar", by: graph().users(ofCalendar: id))
      return try store.deleteCalendar(id)
    }
  }

  func register<T>(_ write: (Date) throws -> T) throws -> T {
    let time = currentTime()
    try prepareForOperation(at: time)
    let result = try write(time)
    planNextEvaluation(after: time)
    reloadEventTriggers()
    return result
  }

  func reloadEventTriggers() {
    guard phase == .ready else { return }
    areEventTriggersOutdated = true
    tick()
  }
}

extension Date {
  var truncatedToMillis: Date {
    let rounded = Date(millisSince1970: millisSince1970)
    return rounded <= self ? rounded : Date(millisSince1970: millisSince1970 - 1)
  }
}
