import Foundation
import OrbeJobCore

/// ジョブの起動と、予定の回の動詞。
extension ControlServer {
  private static let longestPlanList = 1000

  /// `jobId` は、`workspaceId` と一緒にだけ渡せる。
  private static func jobScope(_ p: ControlParams) throws(ControlError) -> JobScope {
    let workspace = try p.optionalWorkspaceId()
    guard let job = try p.optionalString("jobId") else {
      return workspace.map(JobScope.workspace) ?? .all
    }
    guard let workspace else { throw p.missing("workspaceId") }
    return .job(JobKey(workspace: workspace, id: job))
  }

  static func jobKey(_ p: ControlParams) throws(ControlError) -> JobKey {
    JobKey(workspace: try p.workspaceId(), id: try p.string("jobId"))
  }

  private static func plannedRunKey(_ p: ControlParams) throws(ControlError) -> PlannedRunKey {
    PlannedRunKey(
      trigger: TriggerAddress(job: try jobKey(p), trigger: try p.string("triggerId")),
      scheduledAt: try p.dateTime("scheduledAt"))
  }

  @MainActor
  static func listPlannedRuns(_ jobs: JobRunner, _ p: ControlParams) throws -> [String: Any] {
    let scope = try jobScope(p)
    let days = try p.optionalInt("days", in: 1...366) ?? 7
    let plans = try jobs.plannedRuns(
      in: scope, within: TimeInterval(days * 24 * 60 * 60), limit: longestPlanList)
    return [
      "plans": plans.runs.map(JobRunControlJSON.plan), "truncated": plans.isTruncated,
    ]
  }

  @MainActor
  static func operatePlannedRun(_ jobs: JobRunner, _ p: ControlParams) throws -> [String: Any] {
    let action = try p.string("action")
    let key = try plannedRunKey(p)
    var started: UUID?
    switch action {
    case "hold": try jobs.hold(key)
    case "release": started = try jobs.release(key)
    case "skip": try jobs.skip(key)
    case "runNow": started = try jobs.start(key)
    default: throw p.invalid("action", "pass hold, release, skip, or runNow")
    }
    var result: [String: Any] = ["ok": true]
    result["runId"] = started?.uuidString
    return result
  }

  @MainActor
  static func reschedulePlannedRun(_ jobs: JobRunner, _ p: ControlParams) throws -> [String: Any] {
    let key = try plannedRunKey(p)
    try jobs.reschedule(key, to: try p.dateTime("startsAt"))
    return ["ok": true]
  }

  @MainActor
  static func startJob(_ jobs: JobRunner, _ p: ControlParams) throws -> [String: Any] {
    let key = try jobKey(p)
    let params = try p.optionalJsonObject("params") ?? [:]
    return ["runId": try jobs.start(key, params: params).uuidString]
  }

  /// イベントの付帯情報の、JSON にしたときの長さの上限（バイト）。
  private static let largestPayload = 256 * 1024

  @MainActor
  static func emitEvent(_ jobs: JobRunner, _ p: ControlParams) throws -> [String: Any] {
    let workspace = try p.workspaceId()
    let event = try p.string("event")
    if let issue = EventSource.eventNameIssue(event) { throw p.invalid("event", issue) }
    let payload = p.optionalJson("payload") ?? .null
    if payload.isNestedTooDeep {
      throw p.invalid("payload", JSONReadError.nestedTooDeep.reason)
    }
    guard payload.compactText.utf8.count <= largestPayload else {
      throw p.invalid("payload", "larger than \(largestPayload) bytes")
    }
    let emitted = try jobs.emit(event, payload: payload, in: workspace)
    return ["triggers": emitted.map(JobRunControlJSON.emitted)]
  }
}

/// 実行の動詞。
extension ControlServer {
  @MainActor
  static func listJobRuns(_ jobs: JobRunner, _ p: ControlParams) throws -> [String: Any] {
    let scope = try jobScope(p)
    let before = try p.optionalInt("before")
    let limit = try p.optionalInt("limit", in: 1...500) ?? 50
    let page = try jobs.history(in: scope, before: before, limit: limit)
    let waits = try jobs.waits()
    var result: [String: Any] = [
      "runs": page.runs.map { JobRunControlJSON.summary($0, waits: waits[$0.id] ?? []) },
      "waitingRuns": jobs.runs.waitingRuns(in: scope).count,
    ]
    result["nextBefore"] = page.next
    return result
  }

  @MainActor
  static func getJobRun(_ jobs: JobRunner, _ p: ControlParams) throws -> [String: Any] {
    try detail(
      of: try p.runId(), in: jobs, includesWholePayload: try p.optionalBool("fullPayload") ?? false)
  }

  @MainActor
  private static func detail(
    of run: UUID, in jobs: JobRunner, includesWholePayload: Bool = false
  ) throws -> [String: Any] {
    let detail = try jobs.detail(of: run)
    return [
      "run": JobRunControlJSON.detail(
        detail, waits: try jobs.waits()[run] ?? [], quotaWaits: jobs.quotaWaits(of: run),
        includesWholePayload: includesWholePayload),
      "waitingRuns": jobs.runs.waitingRuns(in: .job(detail.summary.job)).count,
    ]
  }

  func waitForJobRun(id: Any?, params p: ControlParams, conn: Connection) {
    let run: UUID
    let timeoutMs: Int
    do throws(ControlError) {
      run = try p.runId()
      timeoutMs = try WaitTimeout.parse(p, default: WaitTimeout.promptDefaultMs)
    } catch {
      return conn.respond(id: id, result: .failure(error))
    }
    withJobs(id: id, conn: conn, missing: "run") { [conn] jobs in
      // 待つ間に切れた接続を、時間切れまで残さない。
      try jobs.wait(for: run, seconds: TimeInterval(timeoutMs) / 1000) { [weak conn] timedOut in
        let result: Result<Any, ControlError>
        do {
          var fields = try Self.detail(of: run, in: jobs)
          if timedOut { fields["timedOut"] = true }
          result = .success(fields)
        } catch { result = .failure(Self.jobError(error, missing: "run")) }
        self.queue.async { conn?.respond(id: id, result: result) }
      }
      return nil
    }
  }

  func readJobRunLog(id: Any?, params p: ControlParams, conn: Connection) {
    let run: UUID
    let range: RunLogRange
    do throws(ControlError) {
      run = try p.runId()
      let step = try p.optionalString("stepId")
      let attempt = try p.optionalInt("attempt")
      let tailBytes = try p.optionalInt("tailBytes", in: 1...StepOutput.limit) ?? 16_384
      if attempt != nil, step == nil { throw p.missing("stepId") }
      range = RunLogRange(step: step, attempt: attempt, tailBytes: tailBytes)
    } catch {
      return conn.respond(id: id, result: .failure(error))
    }
    withJobs(id: id, conn: conn, missing: "run") { jobs in
      try jobs.readLog(of: run, range) { log in
        let result: [String: Any] = [
          "attempts": log.attempts.map(JobRunControlJSON.attempt), "truncated": log.isTruncated,
        ]
        self.queue.async { conn.respond(id: id, result: .success(result)) }
      }
      return nil
    }
  }

  func openJobConversation(id: Any?, params p: ControlParams, conn: Connection) {
    let run: UUID
    let step: String?
    do throws(ControlError) {
      run = try p.runId()
      step = try p.optionalString("stepId")
    } catch {
      return conn.respond(id: id, result: .failure(error))
    }
    withJobs(id: id, conn: conn, missing: "run") { jobs in
      guard let target = self.target else {
        throw ControlError(code: -32000, message: "no window")
      }
      return try target.controlOpenConversation(try jobs.conversationsToOpen(of: run, step: step))
        .get()
    }
  }

  @MainActor
  static func operateJobStep(_ jobs: JobRunner, _ p: ControlParams) throws -> [String: Any] {
    let action = try p.string("action")
    let step = StepAddress(run: try p.runId(), step: try p.string("stepId"))
    var reset: [String] = []
    switch action {
    case "hold": try jobs.hold(step)
    case "release": try jobs.release(step)
    case "skip": try jobs.skip(step)
    case "forceSucceed": reset = try jobs.forceSucceed(step)
    default: throw p.invalid("action", "pass hold, release, skip, or forceSucceed")
    }
    return ["ok": true, "resetStepIds": reset]
  }

  @MainActor
  static func rerunJob(_ jobs: JobRunner, _ p: ControlParams) throws -> [String: Any] {
    let run = try p.runId()
    let steps = try p.optionalStrings("stepIds")
    if steps?.isEmpty == true { throw p.invalid("stepIds", "pass at least one step, or omit it") }
    return ["ok": true, "resetStepIds": try jobs.rerun(run, from: steps.map(Set.init))]
  }

  @MainActor
  static func cancelJobRun(_ jobs: JobRunner, _ p: ControlParams) throws -> [String: Any] {
    try jobs.cancel(try p.runId())
    return ["ok": true]
  }
}
