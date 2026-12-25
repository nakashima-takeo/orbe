import Foundation
import OrbeJobCore

// ジョブと排他リソースの、登録と確認の操作。

let jobDefinitionUsageLines = [
  "orb job list [--workspace <id|current>] [--json]",
  "orb job get <job> [--workspace <id|current>] [--json]",
  "orb job set (--file <path> | --stdin) --workspace <id> [--version <n>] [--json]",
  "orb job dry-run (--file <path> | --stdin) --workspace <id> [--days <n>] [--json]",
  "orb job enable|disable|delete <job> [--workspace <id|current>] [--json]",
  "orb job export [--workspace <id|current>] [--json]",
  "orb job import (--file <path> | --stdin) --workspace <id> [--json]",
  "orb job resource list [--json]",
  "orb job resource set <name> --capacity <n> [--version <n>] [--json]",
  "orb job resource delete <name> [--json]",
]

let jobDefinitionUsageNotes = """
  Without --workspace, export, emit and the commands that take <job> use the
  workspace of the current tab (ORBE_TAB), then the workspace of the job that
  runs the command (ORBE_JOB_WORKSPACE). list, and plans and runs without <job>,
  cover every workspace instead. set, dry-run and import always require
  --workspace <id>, and refuse current: it is the active workspace, not the
  calling one.
  list marks a job whose workspace no longer exists as missing-workspace, a job
  whose stored definition cannot be read as unreadable, and a job with a trigger
  that was stopped after starting it too often as stopped-trigger. enable starts
  the stopped triggers again.
  get prints only the definition to stdout, and its version, its state and the
  state of the triggers other than schedule to stderr. To change a job, edit
  that JSON and pass it to set with --version; without --version, set registers
  a new job.
  dry-run registers nothing. It prints the errors and warnings of the
  definition, the time limit of each step in seconds, and the planned start
  times in the next --days days (1 to 366, default 31), at most 1000. It exits
  with 1 when the definition has an error.
  delete refuses a job that another job calls or starts after. Deleting a job
  also interrupts its unfinished runs and deletes its run history.
  export prints the jobs of a workspace with the calendars and resources they
  use. import only adds: it leaves identical entries as they are, and changes
  nothing at all when an entry with the same id has different content.
  A resource that is not registered has a capacity of 1.
  Warnings go to stderr and do not change the exit code.
  """

let jobDefinitionActions: [String: ([String]) -> Never] = [
  "list": jobList, "get": jobGet, "set": jobSet, "dry-run": jobDryRun,
  "enable": { jobOperate("enable", $0) }, "disable": { jobOperate("disable", $0) },
  "delete": { jobOperate("delete", $0) }, "export": jobExport, "import": jobImport,
  "resource": { commandGroup($0, "job resource", jobResourceActions, jobUsage) },
]

private let jobResourceActions: [String: ([String]) -> Never] = [
  "list": jobResourceList, "set": jobResourceSet, "delete": jobResourceDelete,
]

// MARK: - ジョブ

private func jobList(_ args: [String]) -> Never {
  var rest = args
  let workspace = takeWorkspaceToken(&rest)
  if hasHelp(rest) { usageExit(jobUsage, 0) }
  rejectLeftovers(rest, positionals: 0)
  respond(callJobOrExit("job_list", scopeParams(nil, workspace))) { result in
    for job in result["jobs"]?.elements ?? [] {
      let marks = [
        job["workspaceExists"]?.flag == false ? "missing-workspace" : nil,
        job["error"] == nil ? nil : "unreadable",
        job["stoppedTriggers"]?.elements.isEmpty == false ? "stopped-trigger" : nil,
      ].compactMap(\.self)
      printRow([
        job["workspaceId"]?.text, job["jobId"]?.text, job["version"]?.integer.map(String.init),
        stateText(job), marks.isEmpty ? nil : marks.joined(separator: ","), job["name"]?.text,
      ])
    }
  }
}

private func stateText(_ job: JSONValue) -> String {
  job["enabled"]?.flag == true ? "enabled" : "disabled"
}

private func jobGet(_ args: [String]) -> Never {
  let (job, workspace) = takeJob(args, verb: "job get")
  let params = ["workspaceId": resolveJobWorkspace(workspace), "jobId": JSONValue.string(job)]
  respond(callJobOrExit("job_get", params)) { result in
    let job = JSONValue.object(result)
    printDefinition(job, state: stateText(job))
    for trigger in job["triggers"]?.elements ?? [] { stderrLine(triggerText(trigger)) }
  }
}

private func triggerText(_ trigger: JSONValue) -> String {
  var parts = [trigger["state"]?.text ?? ""]
  if let reason = trigger["reason"]?.text { parts.append(tsvCell(reason)) }
  if let startsAt = trigger["startsAt"]?.text { parts.append("starts the job at \(startsAt)") }
  if let check = trigger["lastCheck"], let at = check["at"]?.text {
    let result = check["succeeded"]?.flag == true ? "succeeded" : "failed"
    let reason = check["reason"]?.text.map { " (\(tsvCell($0)))" } ?? ""
    parts.append("last check \(result) at \(at)\(reason)")
  }
  return "trigger \(trigger["triggerId"]?.text ?? ""): \(parts.joined(separator: "; "))"
}

private func jobOperate(_ action: String, _ args: [String]) -> Never {
  let (job, workspace) = takeJob(args, verb: "job \(action)")
  let params = [
    "workspaceId": resolveJobWorkspace(workspace), "jobId": .string(job),
    "action": .string(action),
  ]
  respond(callJobOrExit("job_operate", params)) { _ in print("ok: \(action) \(tsvCell(job))") }
}

/// `<job> [--workspace <id|current>]` を読む。
func takeJob(_ args: [String], verb: String) -> (job: String, workspace: String?) {
  var rest = args
  let workspace = takeWorkspaceToken(&rest)
  if hasHelp(rest) { usageExit(jobUsage, 0) }
  rejectLeftovers(rest, positionals: 1)
  guard let job = rest.first else { usageDie("\(verb) requires <job>") }
  return (job, workspace)
}

private func jobSet(_ args: [String]) -> Never {
  var rest = args
  let version = takeIntOption(&rest, "--version", requires: "a version number")
  let (definition, workspace) = takeWorkspaceDocument(&rest, verb: "job set")
  var params = ["workspaceId": workspace, "definition": definition]
  params["version"] = version.map(JSONValue.init(integer:))
  let result = callJobOrExit("job_set", params)
  noteWhatStaysStopped(result)
  respond(result) { result in
    printIssues("warning", result["warnings"])
    printRow([result["jobId"]?.text, result["version"]?.integer.map(String.init)])
  }
}

private func jobDryRun(_ args: [String]) -> Never {
  var rest = args
  let days = takeIntOption(&rest, "--days", requires: "a positive <n>")
  let (definition, workspace) = takeWorkspaceDocument(&rest, verb: "job dry-run")
  var params = ["workspaceId": workspace, "definition": definition]
  params["days"] = days.map(JSONValue.init(integer:))
  let result = callJobOrExit("job_dry_run", params)
  if result["truncated"]?.flag == true {
    stderrLine("truncated: later planned runs omitted (lower --days)")
  }
  noteWhatStaysStopped(result)
  if wantJSON { printJSON(.object(result)) } else { printDryRun(result) }
  exit(result["issues"]?.elements.isEmpty == true ? 0 : 1)
}

private func printDryRun(_ result: [String: JSONValue]) {
  printIssues("error", result["issues"])
  printIssues("warning", result["warnings"])
  for step in result["steps"]?.elements ?? [] {
    printRow(["step", step["stepId"]?.text, step["timeoutSeconds"]?.integer.map(String.init)])
  }
  for plan in result["plans"]?.elements ?? [] {
    printRow(["plan", plan["triggerId"]?.text, plan["scheduledAt"]?.text])
  }
}

/// 無効のジョブと、止めたきっかけは、定義を直しても、そのまま変わらない。
private func noteWhatStaysStopped(_ result: [String: JSONValue]) {
  if result["enabled"]?.flag == false {
    stderrLine("disabled: the job does not start automatically (see: orb job enable)")
  }
  for trigger in result["stoppedTriggers"]?.elements ?? [] {
    stderrLine(
      "stopped-trigger: \(tsvCell(trigger.text ?? "")) does not start the job "
        + "(see: orb job enable)")
  }
}

private func jobExport(_ args: [String]) -> Never {
  var rest = args
  let workspace = takeWorkspaceToken(&rest)
  if hasHelp(rest) { usageExit(jobUsage, 0) }
  rejectLeftovers(rest, positionals: 0)
  respond(callJobOrExit("job_export", ["workspaceId": resolveJobWorkspace(workspace)])) {
    if let bundle = $0["bundle"] { printJSON(bundle) }
  }
}

private func jobImport(_ args: [String]) -> Never {
  var rest = args
  let (bundle, workspace) = takeWorkspaceDocument(&rest, verb: "job import")
  let result = callJobOrExit("job_import", ["workspaceId": workspace, "bundle": bundle])
  respond(result) { result in
    printIssues("warning", result["warnings"])
    for (kind, list, id) in [
      ("calendar", "calendars", "calendarId"), ("resource", "resources", "name"),
      ("job", "jobs", "jobId"),
    ] {
      for item in result[list]?.elements ?? [] {
        printRow([
          kind, item[id]?.text, item["version"]?.integer.map(String.init),
          item["added"]?.flag == true ? "added" : "unchanged",
        ])
      }
    }
  }
}

/// `(--file <path> | --stdin) --workspace <id>` を読み、JSON と、ワークスペースの ID を返す。登録する先は、省くことも、`current` で指すことも
/// できない。取り違えると、別のワークスペースでジョブが動き出す。
private func takeWorkspaceDocument(
  _ rest: inout [String], verb: String
) -> (document: JSONValue, workspace: JSONValue) {
  let workspace = takeWorkspaceToken(&rest)
  let source = takeDocumentSource(&rest)
  if hasHelp(rest) { usageExit(jobUsage, 0) }
  rejectLeftovers(rest, positionals: 0)
  guard let workspace else { usageDie("\(verb) requires --workspace <id>") }
  guard let id = UUID(uuidString: workspace)?.uuidString else {
    let hint = callerWorkspaceId().map { "the calling workspace is \($0)" } ?? "see: orb ws list"
    usageDie("\(verb) requires --workspace <id>, not current (the active workspace); \(hint)")
  }
  let document = readDocument(source, verb: verb)
  return (document, .string(id))
}

// MARK: - リソース

private func jobResourceList(_ args: [String]) -> Never {
  if hasHelp(args) { usageExit(jobUsage, 0) }
  rejectLeftovers(args, positionals: 0)
  respond(callJobOrExit("job_resource_list", [:])) { result in
    for resource in result["resources"]?.elements ?? [] {
      printRow([
        resource["name"]?.text, resource["capacity"]?.integer.map(String.init),
        resource["version"]?.integer.map(String.init),
      ])
    }
  }
}

private func jobResourceSet(_ args: [String]) -> Never {
  var rest = args
  let version = takeIntOption(&rest, "--version", requires: "a version number")
  let capacity = takeIntOption(&rest, "--capacity", requires: "an integer of 1 or more")
  if hasHelp(rest) { usageExit(jobUsage, 0) }
  rejectLeftovers(rest, positionals: 1)
  guard let name = rest.first else { usageDie("job resource set requires <name>") }
  guard let capacity else { usageDie("job resource set requires --capacity <n>") }
  var params = ["name": JSONValue.string(name), "capacity": JSONValue(integer: capacity)]
  params["version"] = version.map(JSONValue.init(integer:))
  respond(callJobOrExit("job_resource_set", params)) {
    printRow([$0["name"]?.text, $0["version"]?.integer.map(String.init)])
  }
}

private func jobResourceDelete(_ args: [String]) -> Never {
  if hasHelp(args) { usageExit(jobUsage, 0) }
  rejectLeftovers(args, positionals: 1)
  guard let name = args.first else { usageDie("job resource delete requires <name>") }
  respond(callJobOrExit("job_resource_delete", ["name": .string(name)])) { _ in
    print("ok: delete \(tsvCell(name))")
  }
}
