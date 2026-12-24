import Foundation
import OrbeJobCore

// ジョブの登録と確認の操作。

let jobDefinitionUsageLines = [
  "orb job list [--workspace <id|current>] [--json]"
]

let jobDefinitionUsageNotes = """
  list prints every workspace unless --workspace is given. A job whose workspace
  no longer exists is marked missing-workspace, and a job whose stored
  definition cannot be read is marked unreadable.
  """

let jobDefinitionActions: [String: ([String]) -> Never] = ["list": jobList]

private func jobList(_ args: [String]) -> Never {
  var rest = args
  let workspace = takeWorkspaceToken(&rest)
  if hasHelp(rest) { usageExit(jobUsage, 0) }
  rejectLeftovers(rest, positionals: 0)
  let params = workspace.map { ["workspaceId": JSONValue.string(resolveWorkspaceId($0))] } ?? [:]
  respond(callJobOrExit("job_list", params)) { result in
    for job in result["jobs"]?.elements ?? [] {
      let marks = [
        job["workspaceExists"]?.flag == false ? "missing-workspace" : nil,
        job["error"] == nil ? nil : "unreadable",
      ].compactMap(\.self)
      printRow([
        job["workspaceId"]?.text, job["jobId"]?.text, job["version"]?.integer.map(String.init),
        job["enabled"]?.flag == true ? "enabled" : "disabled",
        marks.isEmpty ? nil : marks.joined(separator: ","), job["name"]?.text,
      ])
    }
  }
}
