import Foundation

let harnessUsageLines = [
  "orb harness status [--workspace <id|current>] [--dir <absPath>] [--json]",
  "orb harness plugin list [--workspace <id|current>] [--dir <absPath>] [--json]",
  "orb harness plugin enable|disable|unset <plugin> [--workspace <id|current>] [--json]",
  "orb harness plugin register <absPath|owner/repo|url> [--plugin <name>]... [--auto-update] [--json]",
  "orb harness plugin update <plugin> [--json]",
  "orb harness plugin auto-update <plugin> <on|off> [--json]",
  "orb harness plugin unregister <plugin> [--json]",
  "orb harness agent list [--workspace <id|current>] [--dir <absPath>] [--json]",
  "orb harness priority list [--json]",
  "orb harness priority set <cli>:<model>... [--json]",
  "orb harness priority set (--file <path> | --stdin) [--json]",
  "orb harness priority note <cli>:<model> (--text <note> | --stdin | --clear) [--json]",
  "orb harness priority unset [--json]",
  "orb harness trust list [--json]",
  "orb harness trust revoke <absPath> [--kind <git|directory>] [--json]",
]

let harnessUsage = """
  orb harness — harness plugins, agents, fallback priority and repository trust

  USAGE:
  \(usageBlock(harnessUsageLines))

  --workspace <id|current> selects the workspace whose overrides are read or
  written (default: the active workspace for reads, global for writes).
  --dir <absPath> selects the directory used to find the repository; it must
  be an existing directory given as an absolute path (default: the root
  directory of the workspace). The two flags are independent.
  status prints the whole catalog: plugins, standalone skills / agents / MCP
  servers / hooks, diagnostics and repository trust.
  plugin enable / disable write an explicit state; unset removes the workspace
  override (with --workspace) or restores the global default (enabled).
  plugin register adds a plugin to the user layer. An absolute path registers a
  local folder in place; owner/repo or a URL fetches from GitHub over https or
  SSH and keeps the fetched commit. A GitHub URL may contain /tree/<ref>/<path>.
  When the repository is a marketplace with several plugins, nothing is
  registered and stderr lists them: pass --plugin once for each one to register.
  --auto-update updates the plugin at launch and every hour; updated hooks and
  MCP servers then run without confirmation. update fetches the latest commit
  now. Stopping register before it finishes cancels the registration; an update
  continues in Orbe. unregister removes the registration; a local folder is
  kept.
  priority is the model fallback order shared by the whole app: list prints
  <rank> <cli> <model> <note>, set replaces the order and unset clears it.
  Candidates are <cli>:<model> with cli one of claude, codex, agy. set --file /
  --stdin reads a JSON array of {"cli", "model", "note"?}; candidates given as
  <cli>:<model> have no usage note. note writes or clears the usage note of one
  candidate. The note is a single line of at most 200 Unicode scalars. Agents
  with the Agent tool read it when they choose a model for a child agent.
  plugin list ends each row with element counts, diag:N (errors and warnings)
  and notes:N (items that Orbe does not load, with no action needed), then the
  source: local:<path>, github:<repository>@<commit> auto:<on|off>, or - for a
  plugin of the repository. <repository> is owner/repo, preceded by the host
  unless it is github.com. failed:<reason> follows while the last check or
  update has failed. An MCP server in the state skipped is defined correctly
  but not launched by Orbe.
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
      "plugin": runHarnessPlugin, "agent": runHarnessAgent, "priority": runHarnessPriority,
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
      "register": harnessPluginRegister, "update": harnessPluginUpdate,
      "auto-update": harnessPluginAutoUpdate, "unregister": harnessPluginUnregister,
    ], harnessUsage)
}

private func runHarnessAgent(_ args: [String]) -> Never {
  commandGroup(
    args, "harness agent",
    ["list": { harnessRead($0, method: "harness_agent_list", render: printHarnessAgentList) }],
    harnessUsage)
}

private func runHarnessPriority(_ args: [String]) -> Never {
  commandGroup(
    args, "harness priority",
    [
      "list": harnessPriorityList, "set": harnessPrioritySet, "note": harnessPriorityNote,
      "unset": harnessPriorityUnset,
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

func harnessRespond(_ result: Any, _ render: ([String: Any]) -> Void) -> Never {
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
  var rest = args
  let source = takeDocumentSource(&rest)
  if hasHelp(rest) { usageExit(harnessUsage, 0) }
  rejectLeftovers(rest, positionals: rest.count)
  let chain: Any
  switch (rest.isEmpty, source.file != nil || source.useStdin) {
  case (false, false): chain = rest.map(harnessCandidate)
  case (true, true): chain = readHarnessPriorityChain(source)
  case (true, false):
    usageDie("harness priority set requires <cli>:<model>..., --file or --stdin")
  case (false, true): usageDie("pass only one of <cli>:<model>... / --file / --stdin")
  }
  harnessRespond(callOrExit("harness_priority_set", ["chain": chain]), printHarnessPrioritySet)
}

private func harnessCandidate(_ token: String) -> [String: Any] {
  guard let colon = token.firstIndex(of: ":"), colon != token.startIndex,
    token.index(after: colon) != token.endIndex
  else { usageDie("invalid candidate: \(tsvCell(token)) (pass <cli>:<model>)") }
  return ["cli": String(token[..<colon]), "model": String(token[token.index(after: colon)...])]
}

private func readHarnessPriorityChain(_ source: DocumentSource) -> Any {
  let document = readDocument(source, verb: "harness priority set")
  guard case .array = document,
    let chain = try? JSONSerialization.jsonObject(with: Data(document.compactText.utf8))
  else { usageDie("harness priority set requires a JSON array of candidates") }
  return chain
}

private func harnessPriorityNote(_ args: [String]) -> Never {
  var rest = args
  let text = takeOption(&rest, "--text", requires: "a value (use --stdin for text starting with -)")
  let useStdin = takeFlag(&rest, "--stdin")
  let clears = takeFlag(&rest, "--clear")
  if hasHelp(rest) { usageExit(harnessUsage, 0) }
  rejectLeftovers(rest, positionals: 1)
  guard let token = rest.first else { usageDie("harness priority note requires <cli>:<model>") }
  guard [text != nil, useStdin, clears].count(where: \.self) == 1 else {
    usageDie("pass exactly one of --text / --stdin / --clear")
  }
  let candidate = harnessCandidate(token)
  var params = candidate
  params["note"] = clears ? NSNull() : text ?? readSingleLineStdin()
  harnessRespond(callOrExit("harness_priority_note_set", params)) {
    printHarnessPriorityNote($0, candidate: candidate)
  }
}

private func readSingleLineStdin() -> String {
  let data = FileHandle.standardInput.readDataToEndOfFile()
  guard var text = String(data: data, encoding: .utf8) else {
    usageDie("--stdin is not valid UTF-8")
  }
  if text.hasSuffix("\n") || text.hasSuffix("\r\n") { text.removeLast() }
  return text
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
