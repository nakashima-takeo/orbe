import Foundation

// `orb harness <グループ> <操作>` の実装と usage。各操作は control の `harness_*` 動詞 1 つへ対応する。引数は
// フラグの抽出 → --help → 残余の検査 → socket に触れない構文の検証（違反は exit 2）→ `current` の解決、の順に扱う。
// CLI 名・モデル名・識別子・ディレクトリの実在・workspace の実在は control が検証する。ORBE_TAB は読まない。

// MARK: - usage

let harnessUsageLines = [
  "orb harness status [--workspace <id|current>] [--dir <absPath>] [--json]",
  "orb harness plugin list [--workspace <id|current>] [--dir <absPath>] [--json]",
  "orb harness plugin enable|disable|unset <plugin> [--workspace <id|current>] [--json]",
  "orb harness role list [--workspace <id|current>] [--dir <absPath>] [--json]",
  "orb harness priority list [--workspace <id|current>] [--dir <absPath>] [--json]",
  "orb harness priority set <cli>:<model>... [--role <name>] [--workspace <id|current>] [--json]",
  "orb harness priority set --empty [--role <name>] --workspace <id|current> [--json]",
  "orb harness priority unset [--role <name>] [--workspace <id|current>] [--json]",
  "orb harness trust list [--json]",
  "orb harness trust revoke <absPath> [--kind <git|directory>] [--json]",
]

let harnessUsage = """
  orb harness — harness plugins, roles, fallback priorities and repository trust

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
  priority set writes the fallback priority, the global default or a role's
  (--role); candidates are <cli>:<model> with cli one of claude, codex, agy.
  --empty writes an empty workspace override. priority unset removes the
  setting from that scope.
  plugin list and priority list also show settings stored for plugins and roles
  that the catalog does not contain: orphaned (not found in the user layer or
  in the repository of the selected directory) or unknown (loading was
  incomplete). Settings apply by name in every repository: before unset of an
  orphaned setting, confirm that no other repository or worktree uses it.
  trust revoke removes the trust of a repository by a path from trust list or
  by a directory, including a deleted one. Trust is granted only in the
  settings palette of Orbe; this command cannot grant it.
  When a listed catalog is incomplete, stderr says so.
  """

// MARK: - サブコマンド

func runHarness(_ args: [String]) -> Never {
  let rest = Array(args.dropFirst())
  switch args.first {
  case "status": harnessRead(rest, method: "harness_status", render: printHarnessStatus)
  case "plugin": runHarnessPlugin(rest)
  case "role": runHarnessRole(rest)
  case "priority": runHarnessPriority(rest)
  case "trust": runHarnessTrust(rest)
  case nil: harnessUsageExit(2)
  case .some(let other):
    if hasHelp([other]) { harnessUsageExit(0) }
    usageDie("unknown harness command: \(other)")
  }
}

private func harnessUsageExit(_ status: Int32) -> Never {
  print(harnessUsage)
  exit(status)
}

/// `<group>` 直下の操作へ振り分ける。操作が無ければ usage（exit 2）、`--help` は exit 0。
private func harnessGroup(
  _ args: [String], group: String, _ actions: [String: ([String]) -> Never]
) -> Never {
  guard let action = args.first else { harnessUsageExit(2) }
  if let run = actions[action] { run(Array(args.dropFirst())) }
  if hasHelp([action]) { harnessUsageExit(0) }
  usageDie("unknown harness \(group) command: \(action)")
}

private func runHarnessPlugin(_ args: [String]) -> Never {
  harnessGroup(
    args, group: "plugin",
    [
      "list": { harnessRead($0, method: "harness_plugin_list", render: printHarnessPluginList) },
      "enable": { harnessPluginSet($0, action: "enable", enabled: true) },
      "disable": { harnessPluginSet($0, action: "disable", enabled: false) },
      "unset": { harnessPluginSet($0, action: "unset", enabled: NSNull()) },
    ])
}

private func runHarnessRole(_ args: [String]) -> Never {
  harnessGroup(
    args, group: "role",
    ["list": { harnessRead($0, method: "harness_role_list", render: printHarnessRoleList) }])
}

private func runHarnessPriority(_ args: [String]) -> Never {
  harnessGroup(
    args, group: "priority",
    [
      "list": {
        harnessRead($0, method: "harness_priority_list", render: printHarnessPriorityList)
      },
      "set": harnessPrioritySet,
      "unset": harnessPriorityUnset,
    ])
}

private func runHarnessTrust(_ args: [String]) -> Never {
  harnessGroup(args, group: "trust", ["list": harnessTrustList, "revoke": harnessTrustRevoke])
}

// MARK: - 引数

/// `--workspace <id|current>` の生トークン。UUID か `current` でなければ usage エラー。解決は送る直前まで遅らせる。
private func takeHarnessWorkspace(_ args: inout [String]) -> String? {
  guard let token = takeOption(&args, "--workspace", requires: "an <id>") else { return nil }
  guard UUID(uuidString: token) != nil || token == "current" else {
    usageDie("invalid workspace id: \(token)")
  }
  return token
}

private func requireAbsolutePath(_ path: String, _ label: String) {
  guard path.hasPrefix("/") else { usageDie("\(label) requires an absolute path: \(path)") }
}

/// 書込の `scope` と `workspaceId`。`--workspace` が無ければグローバル。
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

// MARK: - 操作

private func harnessRead(
  _ args: [String], method: String, render: ([String: Any]) -> Void
) -> Never {
  var rest = args
  let workspace = takeHarnessWorkspace(&rest)
  let dir = takeOption(&rest, "--dir", requires: "an <absPath>")
  if hasHelp(rest) { harnessUsageExit(0) }
  rejectLeftovers(rest, positionals: 0)
  if let dir { requireAbsolutePath(dir, "--dir") }
  var params: [String: Any] = [:]
  if let workspace { params["workspaceId"] = resolveWorkspaceId(workspace) }
  if let dir { params["dir"] = dir }
  harnessRespond(callOrExit(method, params), render)
}

private func harnessPluginSet(_ args: [String], action: String, enabled: Any) -> Never {
  var rest = args
  let workspace = takeHarnessWorkspace(&rest)
  if hasHelp(rest) { harnessUsageExit(0) }
  rejectLeftovers(rest, positionals: 1)
  guard let plugin = rest.first else { usageDie("harness plugin \(action) requires <plugin>") }
  var params = harnessScopeParams(workspace)
  params["plugin"] = plugin
  params["enabled"] = enabled
  harnessRespond(callOrExit("harness_plugin_set", params)) {
    printHarnessPluginChange($0, action: action)
  }
}

private func harnessPrioritySet(_ args: [String]) -> Never {
  var rest = args
  let role = takeOption(&rest, "--role", requires: "a <name>")
  let workspace = takeHarnessWorkspace(&rest)
  let empty = takeFlag(&rest, "--empty")
  if hasHelp(rest) { harnessUsageExit(0) }
  rejectLeftovers(rest, positionals: rest.count)
  if empty {
    guard rest.isEmpty else { usageDie("pass <cli>:<model>... or --empty, not both") }
    guard workspace != nil else {
      usageDie("--empty requires --workspace (use priority unset to clear global priority)")
    }
  } else if rest.isEmpty {
    usageDie("harness priority set requires <cli>:<model>... or --empty")
  }
  let chain = rest.map { token -> [String: Any] in
    guard let colon = token.firstIndex(of: ":"), colon != token.startIndex,
      token.index(after: colon) != token.endIndex
    else { usageDie("invalid candidate: \(tsvCell(token)) (pass <cli>:<model>)") }
    return ["cli": String(token[..<colon]), "model": String(token[token.index(after: colon)...])]
  }
  var params = harnessScopeParams(workspace)
  params["chain"] = chain
  if let role { params["role"] = role }
  harnessRespond(callOrExit("harness_priority_set", params)) {
    printHarnessPriorityChange($0, chain: chain)
  }
}

private func harnessPriorityUnset(_ args: [String]) -> Never {
  var rest = args
  let role = takeOption(&rest, "--role", requires: "a <name>")
  let workspace = takeHarnessWorkspace(&rest)
  if hasHelp(rest) { harnessUsageExit(0) }
  rejectLeftovers(rest, positionals: 0)
  var params = harnessScopeParams(workspace)
  params["chain"] = NSNull()
  if let role { params["role"] = role }
  harnessRespond(callOrExit("harness_priority_set", params)) {
    printHarnessPriorityChange($0, chain: nil)
  }
}

private func harnessTrustList(_ args: [String]) -> Never {
  if hasHelp(args) { harnessUsageExit(0) }
  rejectLeftovers(args, positionals: 0)
  harnessRespond(callOrExit("harness_trust_list", [:]), printHarnessTrustList)
}

private func harnessTrustRevoke(_ args: [String]) -> Never {
  var rest = args
  let kind = takeOption(&rest, "--kind", requires: "git or directory")
  if hasHelp(rest) { harnessUsageExit(0) }
  rejectLeftovers(rest, positionals: 1)
  guard let path = rest.first else { usageDie("harness trust revoke requires <absPath>") }
  requireAbsolutePath(path, "harness trust revoke")
  var params: [String: Any] = ["path": path]
  if let kind { params["kind"] = kind }
  harnessRespond(callOrExit("harness_trust_revoke", params)) {
    printHarnessTrustRevoke($0, path: path)
  }
}
