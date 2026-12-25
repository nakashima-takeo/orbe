import Foundation
import OrbeJobCore

// ジョブの起動と、予定の回・実行・ステップの操作。実行の参照は `Commands+JobHistory.swift` が持つ。

let jobRunUsageLines = [
  "orb job run <job> [--param <name>=<value>]... [--workspace <id|current>] [--json]",
  "orb job emit <event> [--payload <json> | --file <path> | --stdin] "
    + "[--workspace <id|current>] [--json]",
  "orb job plans [<job>] [--workspace <id|current>] [--days <n>] [--json]",
  "orb job hold|release|skip <job> --trigger <id> --at <time> [--workspace <id|current>] [--json]",
  "orb job hold|release|skip <run> --step <id> [--json]",
  "orb job reschedule <job> --trigger <id> --at <time> --to <time> "
    + "[--workspace <id|current>] [--json]",
  "orb job run-now <job> --trigger <id> --at <time> [--workspace <id|current>] [--json]",
  "orb job force-succeed <run> --step <id> [--json]",
  "orb job rerun <run> [--step <id>]... [--json]",
  "orb job cancel <run> [--json]",
  "orb job cancel-waiting <job> [--workspace <id|current>] [--json]",
  "orb job runs [<job>] [--workspace <id|current>] [--before <cursor>] [--limit <n>] [--json]",
  "orb job show <run> [--full] [--json]",
  "orb job wait <run> [--timeout-ms <ms>] [--json]",
  "orb job log <run> [--step <id> [--attempt <n>]] [--tail-bytes <n>] [--json]",
  "orb job open-conversation <run> [--step <id>] [--json]",
]

let jobRunUsageNotes = """
  run starts a job and prints the run id. A --param value is converted to the
  type that the job declares.
  emit starts the jobs of the workspace whose customEvent trigger takes <event>.
  Conditions and arguments read the payload, any JSON up to 262144 bytes, as
  trigger.payload. It prints a line per trigger: the job, the trigger, the
  result, the run id and the reason. The result is accepted (started, or waiting
  for its turn), pending (starts later, merged with other events), skipped (the
  previous run has not ended), closed (outside activeHours or on a closed day),
  notMatched (when is false), stopped (stopped after starting too often; use
  enable to resume) or failed (when has an error). It exits with 1 when a trigger
  is stopped or failed, and with 0 when no trigger takes the event.
  plans lists the planned runs of the next --days days (default 7, max 366).
  <time> is a time with an offset, such as 2026-12-23T09:00:00+09:00; --at takes
  the original time of a planned run, which plans prints in its 4th column.
  hold, release and skip take either --trigger and --at (a planned run) or
  --step (a step of a run). release also undoes a skip. run-now starts a planned
  run ahead of its time.
  rerun starts again from the given steps, or from every step that failed or was
  cancelled. Failed steps with allowFailure are restarted only when given.
  cancel-waiting cancels the runs of the job that have not started yet, and
  leaves the started ones running.
  runs prints newest first, up to --limit runs (default 50, max 500). --before
  takes the cursor that the previous page printed on stderr. Runs called by
  another run are not listed.
  show prints the params and the payload of the trigger only when they are 16384
  bytes or smaller each, and always their sizes as paramsBytes and payloadBytes.
  --full prints them whatever their size.
  wait blocks until the run ends or waits for input (default 3600000 ms). Exit 0:
  succeeded, 3: waiting for input, 4: failed, cancelled or skipped, 124: timed
  out.
  log prints the output of each attempt, oldest first, including the output so
  far of a running step. --tail-bytes is per output (default 16384, max 262144).
  open-conversation selects the tab of an agent's conversation, opening the tab
  if needed. Without --step it picks the conversation that has waited for input
  the longest, then one of a failed step unless the run succeeded, then the one
  that ended last, then a running one. It prints the tab id.
  """

let jobRunActions: [String: ([String]) -> Never] = [
  "run": jobRun, "emit": jobEmit, "plans": jobPlans, "hold": { jobMark("hold", $0) },
  "release": { jobMark("release", $0) }, "skip": { jobMark("skip", $0) },
  "reschedule": jobReschedule, "run-now": jobRunNow, "force-succeed": jobForceSucceed,
  "rerun": jobRerun, "cancel": jobCancel, "cancel-waiting": jobCancelWaiting, "runs": jobRuns,
  "show": jobShow, "wait": jobWait, "log": jobLog, "open-conversation": jobOpenConversation,
]

// MARK: - 引数

private func jobArgument(_ args: [String], _ action: String) -> String {
  guard let job = args.first else { usageDie("job \(action) requires <job>") }
  return job
}

func runArgument(_ args: [String], _ action: String) -> JSONValue {
  guard let token = args.first else { usageDie("job \(action) requires <run>") }
  guard let run = UUID(uuidString: token) else { usageDie("invalid run id: \(token)") }
  return .string(run.uuidString)
}

private func takeTime(_ args: inout [String], _ name: String) -> String? {
  guard let time = takeOption(&args, name, requires: "a <time>") else { return nil }
  guard Date(offsetDateTime: time) != nil else {
    usageDie("invalid \(name): \(Date.offsetDateTimeRule)")
  }
  return time
}

/// 予定の回の指定。
private struct PlannedRunOptions {
  let trigger: String?
  let at: String?
  let workspace: String?

  init(taking args: inout [String]) {
    trigger = takeOption(&args, "--trigger", requires: "an <id>")
    at = takeTime(&args, "--at")
    workspace = takeWorkspaceToken(&args)
  }

  /// 予定の回を指す引数。
  func params(_ args: [String], _ action: String) -> [String: JSONValue] {
    let job = jobArgument(args, action)
    guard let trigger, let at else {
      usageDie("job \(action) requires --trigger <id> and --at <time>")
    }
    return [
      "jobId": .string(job), "triggerId": .string(trigger), "scheduledAt": .string(at),
      "workspaceId": resolveJobWorkspace(workspace),
    ]
  }
}

// MARK: - 起動と予定の回

private func jobRun(_ args: [String]) -> Never {
  var rest = args
  let given = takeOptions(&rest, "--param", requires: "<name>=<value>")
  let (job, workspace) = takeJob(rest, verb: "job run")
  var values: [String: JSONValue] = [:]
  for param in given {
    guard let equals = param.firstIndex(of: "="), equals != param.startIndex else {
      usageDie("invalid --param: \(param) (pass <name>=<value>)")
    }
    let name = String(param[..<equals])
    guard values[name] == nil else { usageDie("--param \(name) is given twice") }
    values[name] = .string(String(param[param.index(after: equals)...]))
  }
  let params: [String: JSONValue] = [
    "jobId": .string(job), "params": .object(values),
    "workspaceId": resolveJobWorkspace(workspace),
  ]
  respond(callJobOrExit("job_start", params)) { print($0["runId"]?.text ?? "") }
}

private func jobEmit(_ args: [String]) -> Never {
  var rest = args
  let workspace = takeWorkspaceToken(&rest)
  let text = takeOption(&rest, "--payload", requires: "a <json> value")
  let source = takeDocumentSource(&rest)
  if hasHelp(rest) { usageExit(jobUsage, 0) }
  rejectLeftovers(rest, positionals: 1)
  guard let event = rest.first else { usageDie("job emit requires <event>") }
  if let issue = EventSource.eventNameIssue(event) { usageDie("<event> \(issue)") }
  let payload = emittedPayload(text, source)
  var params = ["event": .string(event), "workspaceId": resolveJobWorkspace(workspace)]
  params["payload"] = payload
  let result = callJobOrExit("job_emit", params)
  let triggers = result["triggers"]?.elements ?? []
  if triggers.isEmpty {
    stderrLine("no trigger in the workspace takes the event \(tsvCell(event))")
  }
  if wantJSON {
    printJSON(.object(result))
  } else {
    for trigger in triggers {
      printRow(["jobId", "triggerId", "result", "runId", "reason"].map { trigger[$0]?.text })
    }
  }
  // 起動するはずのきっかけが、起動していない。
  let isRefused = triggers.contains { ["stopped", "failed"].contains($0["result"]?.text) }
  exit(isRefused ? 1 : 0)
}

/// 付帯情報を省いたら nil。
private func emittedPayload(_ text: String?, _ source: DocumentSource) -> JSONValue? {
  if source.file != nil || source.useStdin {
    guard text == nil else { usageDie("pass only one of --payload / --file / --stdin") }
    return readDocument(source, verb: "job emit")
  }
  guard let text else { return nil }
  do { return try JSONValue(json: Data(text.utf8)) } catch {
    usageDie("--payload: \(error.reason)")
  }
}

/// `<job>` を省いた一覧は、`--workspace` が無ければ、すべてのワークスペースを対象にする。
func scopeParams(_ job: String?, _ workspace: String?) -> [String: JSONValue] {
  guard let job else {
    return workspace.map { ["workspaceId": .string(resolveWorkspaceId($0))] } ?? [:]
  }
  return ["jobId": .string(job), "workspaceId": resolveJobWorkspace(workspace)]
}

private func jobPlans(_ args: [String]) -> Never {
  var rest = args
  let workspace = takeWorkspaceToken(&rest)
  let days = takeIntOption(&rest, "--days", requires: "a positive <n>")
  if hasHelp(rest) { usageExit(jobUsage, 0) }
  rejectLeftovers(rest, positionals: 1)
  var params = scopeParams(rest.first, workspace)
  params["days"] = days.map(JSONValue.init(integer:))
  let result = callJobOrExit("job_plan_list", params)
  if result["truncated"]?.flag == true {
    stderrLine("truncated: later planned runs omitted (lower --days, or pass a job)")
  }
  respond(result) { result in
    for plan in result["plans"]?.elements ?? [] {
      printRow(
        ["workspaceId", "jobId", "triggerId", "scheduledAt", "startsAt", "status"]
          .map { plan[$0]?.text })
    }
  }
}

/// `--step` があれば実行のステップを、無ければ予定の回を操作する。
private func jobMark(_ action: String, _ args: [String]) -> Never {
  var rest = args
  let step = takeOption(&rest, "--step", requires: "an <id>")
  let planned = PlannedRunOptions(taking: &rest)
  if hasHelp(rest) { usageExit(jobUsage, 0) }
  rejectLeftovers(rest, positionals: 1)
  if let step {
    guard planned.trigger == nil, planned.at == nil else {
      usageDie("pass either --step or --trigger and --at, not both")
    }
    guard planned.workspace == nil else { usageDie("--step does not take --workspace") }
    operateStep(runArgument(rest, action), step, action, verb: action)
  }
  guard planned.trigger != nil || planned.at != nil else {
    usageDie("job \(action) requires --step <id>, or --trigger <id> and --at <time>")
  }
  let params = planned.params(rest, action).merging(["action": .string(action)]) { $1 }
  respond(callJobOrExit("job_plan_operate", params)) { result in
    let started = result["runId"]?.text.map { " (started run \($0))" } ?? ""
    print("ok: \(action) \(plannedRunText(params))\(started)")
  }
}

private func plannedRunText(_ params: [String: JSONValue]) -> String {
  ["jobId", "triggerId", "scheduledAt"].compactMap { params[$0]?.text }.map(tsvCell)
    .joined(separator: " ")
}

private func jobRunNow(_ args: [String]) -> Never {
  var rest = args
  let planned = PlannedRunOptions(taking: &rest)
  if hasHelp(rest) { usageExit(jobUsage, 0) }
  rejectLeftovers(rest, positionals: 1)
  let params = planned.params(rest, "run-now").merging(["action": .string("runNow")]) { $1 }
  respond(callJobOrExit("job_plan_operate", params)) { print($0["runId"]?.text ?? "") }
}

private func jobReschedule(_ args: [String]) -> Never {
  var rest = args
  let planned = PlannedRunOptions(taking: &rest)
  let to = takeTime(&rest, "--to")
  if hasHelp(rest) { usageExit(jobUsage, 0) }
  rejectLeftovers(rest, positionals: 1)
  guard let to else { usageDie("job reschedule requires --to <time>") }
  let params = planned.params(rest, "reschedule").merging(["startsAt": .string(to)]) { $1 }
  respond(callJobOrExit("job_plan_reschedule", params)) { _ in
    print("ok: reschedule \(plannedRunText(params)) -> \(to)")
  }
}

// MARK: - 実行とステップ

private func operateStep(
  _ run: JSONValue, _ step: String, _ action: String, verb: String
) -> Never {
  let params = ["runId": run, "stepId": .string(step), "action": .string(action)]
  respond(callJobOrExit("job_step_operate", params)) {
    print("ok: \(verb) \(run.text ?? "") \(tsvCell(step))\(resetText($0))")
  }
}

/// 未着手に戻したステップ。
private func resetText(_ result: [String: JSONValue]) -> String {
  let steps = (result["resetStepIds"]?.elements ?? []).compactMap(\.text)
  return steps.isEmpty ? "" : " (reset: \(steps.map(tsvCell).joined(separator: ", ")))"
}

private func jobForceSucceed(_ args: [String]) -> Never {
  var rest = args
  let step = takeOption(&rest, "--step", requires: "an <id>")
  if hasHelp(rest) { usageExit(jobUsage, 0) }
  rejectLeftovers(rest, positionals: 1)
  let run = runArgument(rest, "force-succeed")
  guard let step else { usageDie("job force-succeed requires --step <id>") }
  operateStep(run, step, "forceSucceed", verb: "force-succeed")
}

private func jobRerun(_ args: [String]) -> Never {
  var rest = args
  let steps = takeOptions(&rest, "--step", requires: "an <id>")
  if hasHelp(rest) { usageExit(jobUsage, 0) }
  rejectLeftovers(rest, positionals: 1)
  let run = runArgument(rest, "rerun")
  var params = ["runId": run]
  if !steps.isEmpty { params["stepIds"] = .array(steps.map(JSONValue.string)) }
  respond(callJobOrExit("job_rerun", params)) {
    print("ok: rerun \(run.text ?? "")\(resetText($0))")
  }
}

private func jobCancel(_ args: [String]) -> Never {
  if hasHelp(args) { usageExit(jobUsage, 0) }
  rejectLeftovers(args, positionals: 1)
  let run = runArgument(args, "cancel")
  respond(callJobOrExit("job_cancel", ["runId": run])) { _ in
    print("ok: cancel \(run.text ?? "")")
  }
}

private func jobCancelWaiting(_ args: [String]) -> Never {
  let (job, workspace) = takeJob(args, verb: "job cancel-waiting")
  let params = [
    "workspaceId": resolveJobWorkspace(workspace), "jobId": .string(job),
    "action": .string("cancelWaiting"),
  ]
  respond(callJobOrExit("job_operate", params)) {
    print("ok: cancel-waiting \(tsvCell(job)) (runs: \($0["cancelledRuns"]?.integer ?? 0))")
  }
}
