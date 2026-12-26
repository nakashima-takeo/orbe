import Foundation

let harnessUsageLines = [
  "orb harness status [--workspace <id|current>] [--dir <absPath>] [--json]",
  "orb harness plugin list [--workspace <id|current>] [--dir <absPath>] [--json]",
  "orb harness plugin enable|disable|unset <plugin> [--workspace <id|current>] [--json]",
  "orb harness role list [--workspace <id|current>] [--dir <absPath>] [--json]",
  "orb harness priority list [--json]",
  "orb harness priority set <cli>:<model>... [--json]",
  "orb harness priority unset [--json]",
  "orb harness trust list [--json]",
  "orb harness trust revoke <absPath> [--kind <git|directory>] [--json]",
]

let harnessUsage = """
  orb harness — harness plugins, roles, fallback priority and repository trust

  USAGE:
  \(usageBlock(harnessUsageLines))

  --workspace <id|current> selects the workspace whose overrides are read or
  written (default: the active workspace for reads, global for writes).
  --dir <absPath> selects the directory used to find the repository; it must
  be an existing directory given as an absolute path (default: the root
  directory of the workspace). The two flags are independent.
  status prints the whole catalog: plugins, standalone skills / roles / MCP
  servers / hooks, diagnostics, MCP name collisions and repository trust.
  plugin enable / disable write an explicit state; unset removes the workspace
  override (with --workspace) or restores the global default (enabled).
  priority is the model fallback order shared by the whole app: list prints
  <rank> <cli> <model>, set replaces the order and unset clears it. Candidates
  are <cli>:<model> with cli one of claude, codex, agy.
  plugin list also shows settings stored for plugins that the catalog does not
  contain: orphaned (not found in the user layer or in the repository of the
  selected directory) or unknown (loading was incomplete). Settings apply by
  name in every repository: before unset of an orphaned setting, confirm that
  no other repository or worktree uses it.
  trust revoke removes the trust of a repository by a path from trust list or
  by a directory, including a deleted one. Trust is recorded only by a person in
  Orbe, in the confirmation shown when a conversation starts or in the settings
  palette; this command cannot record it. The location of a workspace is trusted
  without a record, so revoking does not stop it.
  When a listed catalog is incomplete, stderr says so.
  """

func runHarness(_ args: [String]) -> Never {
  commandGroup(
    args, "harness",
    [
      "status": { harnessRead($0, method: "harness_status", render: printHarnessStatus) },
      "plugin": runHarnessPlugin, "role": runHarnessRole, "priority": runHarnessPriority,
      "trust": runHarnessTrust,
    ], harnessUsage)
}

private func runHarnessPlugin(_ args: [String]) -> Never {
  commandGroup(
    args, "harness plugin",
    [
      "list": { harnessRead($0, method: "harness_plugin_list", render: printHarnessPluginList) },
      "enable": { harnessPluginSet($0, action: "enable", enabled: true) },
      "disable": { harnessPluginSet($0, action: "disable", enabled: false) },
      "unset": { harnessPluginSet($0, action: "unset", enabled: NSNull()) },
    ], harnessUsage)
}

private func runHarnessRole(_ args: [String]) -> Never {
  commandGroup(
    args, "harness role",
    ["list": { harnessRead($0, method: "harness_role_list", render: printHarnessRoleList) }],
    harnessUsage)
}

private func runHarnessPriority(_ args: [String]) -> Never {
  commandGroup(
    args, "harness priority",
    [
      "list": harnessPriorityList, "set": harnessPrioritySet, "unset": harnessPriorityUnset,
    ], harnessUsage)
}

private func runHarnessTrust(_ args: [String]) -> Never {
  commandGroup(
    args, "harness trust", ["list": harnessTrustList, "revoke": harnessTrustRevoke], harnessUsage)
}

private func requireAbsolutePath(_ path: String, _ label: String) {
  guard path.hasPrefix("/") else { usageDie("\(label) requires an absolute path: \(path)") }
}

private func harnessScopeParams(_ workspace: String?) -> [String: Any] {
  guard let workspace else { return ["scope": "global"] }
  return ["scope": "workspace", "workspaceId": resolveWorkspaceId(workspace)]
}

private func harnessRespond(_ result: Any, _ render: ([String: Any]) -> Void) -> Never {
  if wantJSON {
    printJSON(result)
  } else {
    render(result as? [String: Any] ?? [:])
  }
  exit(0)
}

private func harnessRead(
  _ args: [String], method: String, render: ([String: Any]) -> Void
) -> Never {
  var rest = args
  let workspace = takeWorkspaceToken(&rest)
  let dir = takeOption(&rest, "--dir", requires: "an <absPath>")
  if hasHelp(rest) { usageExit(harnessUsage, 0) }
  rejectLeftovers(rest, positionals: 0)
  if let dir { requireAbsolutePath(dir, "--dir") }
  var params: [String: Any] = [:]
  if let workspace { params["workspaceId"] = resolveWorkspaceId(workspace) }
  if let dir { params["dir"] = dir }
  harnessRespond(callOrExit(method, params), render)
}

private func harnessPluginSet(_ args: [String], action: String, enabled: Any) -> Never {
  var rest = args
  let workspace = takeWorkspaceToken(&rest)
  if hasHelp(rest) { usageExit(harnessUsage, 0) }
  rejectLeftovers(rest, positionals: 1)
  guard let plugin = rest.first else { usageDie("harness plugin \(action) requires <plugin>") }
  var params = harnessScopeParams(workspace)
  params["plugin"] = plugin
  params["enabled"] = enabled
  harnessRespond(callOrExit("harness_plugin_set", params)) {
    printHarnessPluginChange($0, action: action)
  }
}

private func harnessPriorityList(_ args: [String]) -> Never {
  if hasHelp(args) { usageExit(harnessUsage, 0) }
  rejectLeftovers(args, positionals: 0)
  harnessRespond(callOrExit("harness_priority_list", [:]), printHarnessPriorityList)
}

private func harnessPrioritySet(_ args: [String]) -> Never {
  if hasHelp(args) { usageExit(harnessUsage, 0) }
  rejectLeftovers(args, positionals: args.count)
  guard !args.isEmpty else { usageDie("harness priority set requires <cli>:<model>...") }
  let chain = args.map { token -> [String: Any] in
    guard let colon = token.firstIndex(of: ":"), colon != token.startIndex,
      token.index(after: colon) != token.endIndex
    else { usageDie("invalid candidate: \(tsvCell(token)) (pass <cli>:<model>)") }
    return ["cli": String(token[..<colon]), "model": String(token[token.index(after: colon)...])]
  }
  harnessRespond(callOrExit("harness_priority_set", ["chain": chain]), printHarnessPrioritySet)
}

private func harnessPriorityUnset(_ args: [String]) -> Never {
  if hasHelp(args) { usageExit(harnessUsage, 0) }
  rejectLeftovers(args, positionals: 0)
  harnessRespond(callOrExit("harness_priority_set", ["chain": NSNull()])) { _ in
    print("unset: priority")
  }
}

private func harnessTrustList(_ args: [String]) -> Never {
  if hasHelp(args) { usageExit(harnessUsage, 0) }
  rejectLeftovers(args, positionals: 0)
  harnessRespond(callOrExit("harness_trust_list", [:]), printHarnessTrustList)
}

private func harnessTrustRevoke(_ args: [String]) -> Never {
  var rest = args
  let kind = takeOption(&rest, "--kind", requires: "git or directory")
  if hasHelp(rest) { usageExit(harnessUsage, 0) }
  rejectLeftovers(rest, positionals: 1)
  guard let path = rest.first else { usageDie("harness trust revoke requires <absPath>") }
  requireAbsolutePath(path, "harness trust revoke")
  var params: [String: Any] = ["path": path]
  if let kind { params["kind"] = kind }
  harnessRespond(callOrExit("harness_trust_revoke", params)) {
    printHarnessTrustRevoke($0, path: path)
  }
}
