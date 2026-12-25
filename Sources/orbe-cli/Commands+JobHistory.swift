import Foundation
import OrbeJobCore

// 実行の一覧・詳細・完了待ち・ログ。

func jobRuns(_ args: [String]) -> Never {
  var rest = args
  let workspace = takeWorkspaceToken(&rest)
  let before = takeIntOption(&rest, "--before", requires: "a <cursor>")
  let limit = takeIntOption(&rest, "--limit", requires: "a positive <n>")
  if hasHelp(rest) { usageExit(jobUsage, 0) }
  rejectLeftovers(rest, positionals: 1)
  var params = scopeParams(rest.first, workspace)
  params["before"] = before.map(JSONValue.init(integer:))
  params["limit"] = limit.map(JSONValue.init(integer:))
  let result = callJobOrExit("job_run_list", params)
  if let next = result["nextBefore"]?.integer {
    stderrLine("truncated: older runs omitted (pass --before \(next))")
  }
  respond(result) { result in
    for run in result["runs"]?.elements ?? [] { printRow(runCells(run)) }
    if let waiting = result["waitingRuns"]?.integer, waiting > 0 {
      stderrLine("runs waiting to start: \(waiting)")
    }
  }
}

private func runCells(_ run: JSONValue) -> [String?] {
  let waits = (run["waits"]?.elements ?? []).map(waitText)
  return ["runId", "workspaceId", "jobId", "status"].map { run[$0]?.text } + [
    run["triggerId"]?.text ?? run["triggerKind"]?.text, run["acceptedAt"]?.text,
    run["startedAt"]?.text, run["endedAt"]?.text,
    waits.isEmpty ? nil : waits.joined(separator: ","), run["reason"]?.text,
  ]
}

/// `[<ステップ>:]previousRun`、または `[<ステップ>:]<リソース>+<リソース>`。
private func waitText(_ wait: JSONValue) -> String {
  let step = wait["stepId"]?.text.map { "\($0):" } ?? ""
  let resources = (wait["resources"]?.elements ?? []).compactMap(\.text)
  return step + (resources.isEmpty ? "previousRun" : resources.joined(separator: "+"))
}

func jobShow(_ args: [String]) -> Never {
  var rest = args
  let isFull = takeFlag(&rest, "--full")
  if hasHelp(rest) { usageExit(jobUsage, 0) }
  rejectLeftovers(rest, positionals: 1)
  var params = ["runId": runArgument(rest, "show")]
  if isFull { params["full"] = .bool(true) }
  respond(callJobOrExit("job_run_get", params)) { result in
    guard let run = result["run"] else { return }
    printRunFields(run, waitingRuns: result["waitingRuns"]?.integer)
    for (name, size) in [("params", "paramsBytes"), ("payload", "payloadBytes")]
    where run[name] == nil && run[size] != nil {
      stderrLine("\(name) omitted (pass --full)")
    }
    if let error = run["error"]?.text { print("error: \(tsvCell(error))") }
    guard let steps = run["steps"]?.elements else { return }
    print("steps:")
    for step in steps {
      printRow(
        [step["stepId"], step["status"]].map { $0?.text }
          + [
            step["forced"]?.flag == true ? "forced" : step["mark"]?.text,
            step["exitCode"]?.integer.map(String.init), step["calledRunId"]?.text,
            step["reason"]?.text,
          ])
    }
  }
}

/// `waitingRuns` は、同じジョブの、まだ始まっていない実行の数。
private func printRunFields(_ run: JSONValue, waitingRuns: Int?) {
  let caller = run["caller"].map { "\($0["runId"]?.text ?? "") \($0["stepId"]?.text ?? "")" }
  let waits = (run["waits"]?.elements ?? []).map(waitText)
  let worktree = run["worktree"]
  let fields: [(String, String?)] = [
    ("run", run["runId"]?.text), ("workspace", run["workspaceId"]?.text),
    ("job", run["jobId"]?.text), ("status", run["status"]?.text),
    ("reason", run["reason"]?.text),
    ("cancelRequested", run["cancelRequested"]?.flag == true ? "true" : nil),
    ("waits", waits.isEmpty ? nil : waits.joined(separator: ",")),
    ("waitingRuns", waitingRuns.map(String.init)),
    ("triggerKind", run["triggerKind"]?.text), ("trigger", run["triggerId"]?.text),
    ("caller", caller), ("acceptedAt", run["acceptedAt"]?.text),
    ("startedAt", run["startedAt"]?.text), ("endedAt", run["endedAt"]?.text),
    ("carriedOver", run["carriedOver"]?.flag == true ? "true" : nil),
    ("directory", run["directory"]?.text), ("worktree", worktree?["path"]?.text),
    ("worktreeBranch", worktree?["branch"]?.text), ("worktreeState", worktree?["state"]?.text),
    ("worktreeNote", worktree?["note"]?.text), ("artifacts", run["artifacts"]?.text),
    ("params", run["params"]?.compactText),
    ("paramsBytes", run["paramsBytes"]?.integer.map(String.init)),
    ("payload", run["payload"]?.compactText),
    ("payloadBytes", run["payloadBytes"]?.integer.map(String.init)),
  ]
  for case (let name, let value?) in fields { print("\(name): \(tsvCell(value))") }
}

/// 状態を出力し、終わり方を終了コードで伝える。
func jobWait(_ args: [String]) -> Never {
  var rest = args
  let timeoutMs = takeIntOption(&rest, "--timeout-ms", requires: "a positive <milliseconds>")
  if hasHelp(rest) { usageExit(jobUsage, 0) }
  rejectLeftovers(rest, positionals: 1)
  var params = ["runId": runArgument(rest, "wait")]
  params["timeoutMs"] = timeoutMs.map(JSONValue.init(integer:))
  let result = callJobOrExit("job_run_wait", params)
  let status = result["run"]?["status"]?.text
  let isTimedOut = result["timedOut"]?.flag == true
  if wantJSON {
    printJSON(.object(result))
  } else if isTimedOut {
    stderrLine("timed out")
  } else {
    printRow([status, result["run"].flatMap(endReason)])
  }
  switch status {
  case _ where isTimedOut: exit(124)
  case JobRunStatus.succeeded.rawValue: exit(0)
  case JobRunStatus.waitingInput.rawValue: exit(3)
  default: exit(4)
  }
}

/// 実行の理由。失敗か中断で終わった実行に無ければ、その原因になったステップの理由（`<ステップ>: <理由>`）。
private func endReason(_ run: JSONValue) -> String? {
  if let reason = run["reason"]?.text { return reason }
  let failed = JobRunStatus.failed.rawValue
  guard let status = run["status"]?.text,
    [failed, JobRunStatus.cancelled.rawValue].contains(status)
  else { return nil }
  let steps = (run["steps"]?.elements ?? []).compactMap { step -> String? in
    guard step["status"]?.text == status, status != failed || step["allowFailure"]?.flag != true,
      let id = step["stepId"]?.text, let reason = step["reason"]?.text
    else { return nil }
    return "\(id): \(reason)"
  }
  return steps.isEmpty ? nil : steps.joined(separator: "; ")
}

func jobLog(_ args: [String]) -> Never {
  var rest = args
  let step = takeOption(&rest, "--step", requires: "an <id>")
  let attempt = takeIntOption(&rest, "--attempt", requires: "a positive <n>")
  let tailBytes = takeIntOption(&rest, "--tail-bytes", requires: "a positive <n>")
  if hasHelp(rest) { usageExit(jobUsage, 0) }
  rejectLeftovers(rest, positionals: 1)
  var params = ["runId": runArgument(rest, "log")]
  if attempt != nil, step == nil { usageDie("--attempt requires --step <id>") }
  params["stepId"] = step.map(JSONValue.string)
  params["attempt"] = attempt.map(JSONValue.init(integer:))
  params["tailBytes"] = tailBytes.map(JSONValue.init(integer:))
  let result = callJobOrExit("job_run_log", params)
  if result["truncated"]?.flag == true {
    stderrLine("truncated: older attempts omitted (pass --step, or lower --tail-bytes)")
  }
  respond(result) { $0["attempts"]?.elements.forEach(printAttempt) }
}

func jobOpenConversation(_ args: [String]) -> Never {
  var rest = args
  let step = takeOption(&rest, "--step", requires: "an <id>")
  if hasHelp(rest) { usageExit(jobUsage, 0) }
  rejectLeftovers(rest, positionals: 1)
  var params = ["runId": runArgument(rest, "open-conversation")]
  params["stepId"] = step.map(JSONValue.string)
  respond(callJobOrExit("job_open_conversation", params)) {
    print($0["tabId"]?.integer.map(String.init) ?? "")
  }
}

/// 見出しの行に続けて、出力をそのまま出す。
private func printAttempt(_ attempt: JSONValue) {
  let outcome = attempt["succeeded"]?.flag.map { $0 ? "succeeded" : "failed" } ?? "running"
  print("== ", terminator: "")
  printRow([
    attempt["stepId"]?.text, attempt["attempt"]?.integer.map(String.init), outcome,
    attempt["exitCode"]?.integer.map(String.init), attempt["startedAt"]?.text,
    attempt["endedAt"]?.text, attempt["reason"]?.text,
  ])
  for name in ["stdout", "stderr"] {
    guard let output = attempt[name], let text = output["text"]?.text, !text.isEmpty else {
      continue
    }
    let isTruncated = output["truncated"]?.flag == true
    print("-- \(name)" + (isTruncated ? " (tail)" : ""))
    print(text, terminator: text.hasSuffix("\n") ? "" : "\n")
  }
}
