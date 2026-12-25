import Foundation
import OrbeJobCore

/// ジョブ・カレンダー・リソースの登録と確認の動詞。
extension ControlServer {
  /// ドライランが返す予定の、件数の上限。
  private static let longestPlan = 1000

  func explainDefinitions(id: Any?, params _: ControlParams, conn: Connection) {
    let sections = JobGuide.sections.map {
      ["title": $0.title, "lines": $0.lines] as [String: Any]
    }
    let examples = JobGuide.examples.map {
      ["title": $0.title, "tool": $0.tool, "definition": $0.definition.controlValue]
        as [String: Any]
    }
    conn.respond(id: id, result: .success(["sections": sections, "examples": examples]))
  }

  private static func requireFound(_ isFound: Bool) throws -> [String: Any] {
    guard isFound else { throw JobStoreError.notFound }
    return ["ok": true]
  }

  @MainActor
  static func listCalendars(_ jobs: JobRunner, _ p: ControlParams) throws -> [String: Any] {
    let id = try p.optionalString("calendarId")
    let calendars = try jobs.calendars().filter { id == nil || $0.id == id }
    if id != nil, calendars.isEmpty { throw JobStoreError.notFound }
    return [
      "calendars": calendars.map { calendar in
        var row: [String: Any] = [
          "calendarId": calendar.id, "version": calendar.version,
          "definition": calendar.document.controlValue,
        ]
        if case .failure(let error) = calendar.definition { row["error"] = error.reason }
        return row
      }
    ]
  }

  @MainActor
  static func setCalendar(_ jobs: JobRunner, _ p: ControlParams) throws -> [String: Any] {
    let document = JSONValue.object(try p.jsonObject("definition"))
    let version = try p.optionalInt("version")
    let definition = try JobCalendarDefinition(document)
    return [
      "calendarId": definition.id, "version": try jobs.setCalendar(definition, basedOn: version),
    ]
  }

  @MainActor
  static func deleteCalendar(_ jobs: JobRunner, _ p: ControlParams) throws -> [String: Any] {
    try requireFound(jobs.deleteCalendar(p.string("calendarId")))
  }

  @MainActor
  static func listResources(_ jobs: JobRunner, _ p: ControlParams) throws -> [String: Any] {
    [
      "resources": try jobs.resources().map {
        ["name": $0.name, "capacity": $0.capacity, "version": $0.version] as [String: Any]
      }
    ]
  }

  @MainActor
  static func setResource(_ jobs: JobRunner, _ p: ControlParams) throws -> [String: Any] {
    let name = try p.string("name")
    let capacity = try p.int("capacity")
    let version = try p.optionalInt("version")
    let resource = try JobResource(
      .object(["name": .string(name), "capacity": .number(Decimal(capacity))]))
    return ["name": name, "version": try jobs.setResource(resource, basedOn: version)]
  }

  @MainActor
  static func deleteResource(_ jobs: JobRunner, _ p: ControlParams) throws -> [String: Any] {
    try requireFound(jobs.deleteResource(p.string("name")))
  }

  @MainActor
  static func listJobs(_ jobs: JobRunner, _ p: ControlParams) throws -> [String: Any] {
    let scope = try p.optionalWorkspaceId().map(JobScope.workspace) ?? .all
    return [
      "jobs": try jobs.jobs(in: scope).map { job in
        let stopped = try jobs.eventStates(of: job.key).filter { $1.stop != nil }.keys.sorted()
        return summary(of: job, in: jobs).merging(["stoppedTriggers": stopped]) { $1 }
      }
    ]
  }

  @MainActor
  static func getJob(_ jobs: JobRunner, _ p: ControlParams) throws -> [String: Any] {
    let key = try jobKey(p)
    let job = try jobs.jobs(in: .job(key))[0]
    let states = try jobs.eventStates(of: key)
    let triggers = (try? job.definition.get().triggers) ?? []
    let rows = triggers.filter { $0.kind != .schedule }.compactMap { trigger in
      states[trigger.id].map {
        JobRunControlJSON.eventTrigger(
          trigger, $0,
          startsAt: jobs.nextLaunch(of: TriggerAddress(job: key, trigger: trigger.id)))
      }
    }
    return summary(of: job, in: jobs)
      .merging(["definition": job.document.controlValue, "triggers": rows]) { $1 }
  }

  @MainActor
  private static func summary(of job: StoredJob, in jobs: JobRunner) -> [String: Any] {
    var summary: [String: Any] = [
      "workspaceId": job.key.workspace.uuidString,
      "workspaceExists": jobs.hasWorkspace(job.key.workspace), "jobId": job.key.id,
      "version": job.version, "enabled": job.isEnabled,
    ]
    switch job.definition {
    case .success(let definition): summary["name"] = definition.name
    case .failure(let error): summary["error"] = error.reason
    }
    return summary
  }

  @MainActor
  static func setJob(_ jobs: JobRunner, _ p: ControlParams) throws -> [String: Any] {
    let workspace = try p.workspaceId()
    let document = JSONValue.object(try p.jsonObject("definition"))
    let version = try p.optionalInt("version")
    let definition = try JobDefinition(document)
    let registration = try jobs.setJob(definition, in: workspace, basedOn: version)
    return [
      "workspaceId": workspace.uuidString, "jobId": definition.id, "version": registration.version,
      "enabled": registration.isEnabled, "stoppedTriggers": registration.stoppedTriggers,
      "warnings": rows(registration.warnings),
    ]
  }

  @MainActor
  static func dryRunJob(_ jobs: JobRunner, _ p: ControlParams) throws -> [String: Any] {
    let workspace = try p.workspaceId()
    let document = JSONValue.object(try p.jsonObject("definition"))
    let days = try p.int("days", within: JobLimits.dryRunDays)
    let result = try jobs.dryRun(
      document, in: workspace, within: TimeInterval(days) * 24 * 60 * 60, limit: longestPlan)
    var response: [String: Any] = [
      "issues": rows(result.check.issues), "warnings": rows(result.check.warnings),
      "plans": result.plannedRuns.runs.map {
        [
          "triggerId": $0.schedule.address.trigger,
          "scheduledAt": $0.schedule.plan.text(of: $0.run.scheduledAt),
        ]
      },
      "truncated": result.plannedRuns.isTruncated, "stoppedTriggers": result.stoppedTriggers,
    ]
    response["jobId"] = result.definition?.id
    response["currentVersion"] = result.currentVersion
    response["enabled"] = result.isEnabled
    let steps = result.check.issues.isEmpty ? result.definition?.steps ?? [] : []
    response["steps"] = steps.map { step in
      var row: [String: Any] = ["stepId": step.id]
      row["timeoutSeconds"] = step.timeLimitSeconds
      return row
    }
    return response
  }

  private static func rows(_ issues: [JobDefinitionIssue]) -> [[String: Any]] {
    issues.map { ["place": $0.place, "reason": $0.reason] }
  }

  private enum JobAction: String { case enable, disable, delete, cancelWaiting }

  @MainActor
  static func operateJob(_ jobs: JobRunner, _ p: ControlParams) throws -> [String: Any] {
    let key = try jobKey(p)
    guard let action = JobAction(rawValue: try p.string("action")) else {
      throw p.invalid("action", "pass enable, disable, delete, or cancelWaiting")
    }
    switch action {
    case .enable: try jobs.setEnabled(true, key)
    case .disable: try jobs.setEnabled(false, key)
    case .delete: return try requireFound(jobs.delete(key))
    case .cancelWaiting:
      return ["ok": true, "cancelledRuns": try jobs.cancelWaitingRuns(of: key)]
    }
    return ["ok": true]
  }

  @MainActor
  static func exportJobs(_ jobs: JobRunner, _ p: ControlParams) throws -> [String: Any] {
    ["bundle": try jobs.exportBundle(of: p.workspaceId()).controlValue]
  }

  @MainActor
  static func importJobs(_ jobs: JobRunner, _ p: ControlParams) throws -> [String: Any] {
    let workspace = try p.workspaceId()
    let bundle = try JobBundle(.object(p.jsonObject("bundle")))
    let imported = try jobs.importBundle(bundle, into: workspace)
    func items(_ items: [ImportedBundle.Item], _ name: String) -> [[String: Any]] {
      items.map { [name: $0.id, "version": $0.version, "added": $0.isAdded] }
    }
    return [
      "calendars": items(imported.calendars, "calendarId"),
      "resources": items(imported.resources, "name"), "jobs": items(imported.jobs, "jobId"),
      "warnings": rows(imported.warnings),
    ]
  }
}
