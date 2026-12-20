import Foundation

// `orb harness` の人向け出力。外部由来の文字列（未信頼のリポジトリの `.orbe/` から読んだ名前・説明・診断を含む）は
// すべて `tsvCell` に通す。一覧の読込が不完全なときは、表を崩さないよう stderr に 1 行だけ警告する。

// MARK: - 値

private func text(_ value: Any?) -> String {
  guard let value, !(value is NSNull) else { return "-" }
  let rendered = tsvCell(display(value))
  return rendered.isEmpty ? "-" : rendered
}

private func objects(_ value: Any?) -> [[String: Any]] { value as? [[String: Any]] ?? [] }

private func flag(_ value: Any?) -> Bool { value as? Bool == true }

/// `claude:opus,codex:gpt-5`。空は `-`。
private func chainText(_ value: Any?) -> String {
  let chain = objects(value).map { "\(text($0["cli"])):\(text($0["model"]))" }
  return chain.isEmpty ? "-" : chain.joined(separator: ",")
}

/// workspace の上書き。継承は `-`、空の上書きは `(empty)`。
private func overrideChainText(_ value: Any?) -> String {
  guard let chain = value as? [[String: Any]] else { return "-" }
  return chain.isEmpty ? "(empty)" : chainText(chain)
}

private func state(_ element: [String: Any]) -> String {
  if element["validity"] as? String == "invalid" { return "invalid" }
  return flag(element["active"]) ? "active" : "inactive"
}

private func overrideText(_ element: [String: Any]) -> String {
  let status = element["overrideStatus"] as? String
  return status == nil || status == "none" ? "-" : text(status)
}

private func enablement(_ element: [String: Any]) -> String {
  if let override = element["workspaceOverride"] as? Bool {
    return override ? "enabled(ws)" : "disabled(ws)"
  }
  return flag(element["enabled"]) ? "enabled" : "disabled"
}

private func scopeLabel(_ result: [String: Any]) -> String {
  guard result["scope"] as? String == "workspace" else { return "global" }
  return "workspace:\(text(result["workspaceId"]))"
}

private func row(_ cells: [String]) -> String { cells.joined(separator: "\t") }

// MARK: - 不完全の警告

/// 欠落した読込の名前（`incomplete` で `true` のキーと、リポジトリが未解決なら `repository unresolved`）。
private func incompleteReasons(_ result: [String: Any]) -> [String] {
  let incomplete = result["incomplete"] as? [String: Any] ?? [:]
  var reasons = ["userRuntime", "repositoryRuntime", "userInspection", "repositoryInspection"]
    .filter { flag(incomplete[$0]) }
  if (result["repository"] as? [String: Any])?["resolved"] as? Bool == false {
    reasons.append("repository unresolved")
  }
  return reasons
}

private func warnIfIncomplete(_ result: [String: Any]) {
  let reasons = incompleteReasons(result)
  guard !reasons.isEmpty else { return }
  stderrLine(
    "warning: catalog is incomplete (\(reasons.joined(separator: ", "))); results may be partial")
}

// MARK: - status

func printHarnessStatus(_ result: [String: Any]) {
  let workspace = result["workspace"] as? [String: Any] ?? [:]
  print("workspace: \(text(workspace["name"])) (\(text(workspace["id"])))")
  print("userRoot: \(text(result["userRoot"]))")
  print("target: \(text(result["targetPath"]))")
  print("repository: \(repositoryText(result["repository"] as? [String: Any] ?? [:]))")
  let config = result["config"] as? [String: Any] ?? [:]
  print(
    flag(config["available"])
      ? "config: available" : "config: unavailable (\(text(config["unavailableReason"])))")
  let incomplete = ["userRuntime", "repositoryRuntime", "userInspection", "repositoryInspection"]
    .filter { flag((result["incomplete"] as? [String: Any])?[$0]) }
  if !incomplete.isEmpty { print("incomplete: \(incomplete.joined(separator: ", "))") }
  section("plugins:", objects(result["plugins"]).flatMap(pluginBlock))
  section(
    "unmatchedPluginOverrides:",
    objects(result["unmatchedPluginOverrides"]).map {
      "  " + row([text($0["name"]), text($0["catalogStatus"]), enablement($0)])
    })
  let standalone = result["standalone"] as? [String: Any] ?? [:]
  for source in ["user", "repository"] {
    guard let package = standalone[source] as? [String: Any] else { continue }
    section("standalone (\(source)):", elementRows(package, indent: "  "))
  }
  section(
    "mcpCollisions:",
    objects(result["mcpCollisions"]).map { collision in
      let sources = objects(collision["sources"]).map { source in
        source["plugin"].map { "\(text(source["source"])):\(text($0))" } ?? text(source["source"])
      }
      let message = (collision["diagnostic"] as? [String: Any])?["message"]
      return "  "
        + row([text(collision["serverName"]), sources.joined(separator: ","), text(message)])
    })
  section("diagnostics:", diagnosticRows(result))
}

private func section(_ title: String, _ lines: [String]) {
  guard !lines.isEmpty else { return }
  print(title)
  for line in lines { print(line) }
}

private func repositoryText(_ repository: [String: Any]) -> String {
  guard flag(repository["resolved"]) else {
    return "unresolved (\(text(repository["path"])))"
  }
  let scope = repository["scope"] as? [String: Any] ?? [:]
  let label = "\(text(scope["kind"])) \(text(scope["path"]))"
  guard flag(repository["trusted"]) else { return "untrusted (\(label))" }
  return "trusted (\(label), since \(text(repository["trustedAt"])))"
}

private func counts(_ plugin: [String: Any]) -> [String] {
  let diagnostics =
    objects(plugin["diagnostics"]).count + objects(plugin["sectionDiagnostics"]).count
    + ["skills", "roles", "mcpServers", "hooks"].flatMap { objects(plugin[$0]) }
    .reduce(0) { $0 + objects($1["diagnostics"]).count }
  return [
    "skills:\(objects(plugin["skills"]).count)", "roles:\(objects(plugin["roles"]).count)",
    "mcp:\(objects(plugin["mcpServers"]).count)", "hooks:\(objects(plugin["hooks"]).count)",
    "diag:\(diagnostics)",
  ]
}

private func pluginBlock(_ plugin: [String: Any]) -> [String] {
  let head = row([
    text(plugin["name"]), text(plugin["source"]), state(plugin), enablement(plugin),
    overrideText(plugin), counts(plugin).joined(separator: " "),
  ])
  return ["  " + head] + elementRows(plugin, indent: "    ")
}

private func elementRows(_ package: [String: Any], indent: String) -> [String] {
  let skills = objects(package["skills"]).map {
    row(["skill", text($0["name"]), state($0), overrideText($0), text($0["description"])])
  }
  let roles = objects(package["roles"]).map {
    row([
      "role", text($0["name"]), state($0), overrideText($0),
      flag($0["hasInstructions"]) ? "instructions" : "-", text($0["description"]),
    ])
  }
  let servers = objects(package["mcpServers"]).map {
    row([
      "mcp", text($0["name"]), state($0), text(($0["transport"] as? [String: Any])?["type"]),
      overrideText($0), flag($0["conflicted"]) ? "conflicted" : "-",
    ])
  }
  let hooks = objects(package["hooks"]).map {
    row([
      "hook", text($0["event"]), state($0), text(($0["command"] as? [String: Any])?["value"]),
    ])
  }
  return (skills + roles + servers + hooks).map { indent + $0 }
}

/// 層・パッケージ・要素の全診断。要素の診断は message の前に要素名を置く。
private func diagnosticRows(_ result: [String: Any]) -> [String] {
  var rows: [String] = []
  func add(_ diagnostic: Any?, source: Any?, plugin: Any?, section: String, name: Any? = nil) {
    guard let diagnostic = diagnostic as? [String: Any] else { return }
    let message = name.map { "\(text($0)): \(text(diagnostic["message"]))" }
    rows.append(
      "  "
        + row([
          text(diagnostic["severity"]), text(source), text(plugin), section,
          text(diagnostic["code"]), message ?? text(diagnostic["message"]),
        ]))
  }
  func addLayer(_ layer: [String: Any]) {
    add(
      layer["diagnostic"], source: layer["source"], plugin: layer["plugin"],
      section: text(layer["section"]))
  }
  func addElements(_ package: [String: Any], plugin: Any?) {
    let sections = [
      ("skills", "skills"), ("roles", "roles"), ("mcpServers", "mcp"), ("hooks", "hooks"),
    ]
    for (key, section) in sections {
      for element in objects(package[key]) {
        for diagnostic in objects(element["diagnostics"]) {
          add(
            diagnostic, source: element["source"], plugin: plugin, section: section,
            name: element["name"] ?? element["event"])
        }
      }
    }
  }
  objects(result["layerDiagnostics"]).forEach(addLayer)
  for plugin in objects(result["plugins"]) {
    for diagnostic in objects(plugin["diagnostics"]) {
      add(diagnostic, source: plugin["source"], plugin: plugin["name"], section: "root")
    }
    objects(plugin["sectionDiagnostics"]).forEach(addLayer)
    addElements(plugin, plugin: plugin["name"])
  }
  let standalone = result["standalone"] as? [String: Any] ?? [:]
  for source in ["user", "repository"] {
    guard let package = standalone[source] as? [String: Any] else { continue }
    objects(package["diagnostics"]).forEach(addLayer)
    addElements(package, plugin: nil)
  }
  return rows
}

// MARK: - 一覧

func printHarnessPluginList(_ result: [String: Any]) {
  warnIfIncomplete(result)
  for plugin in objects(result["plugins"]) {
    print(
      row(
        [
          text(plugin["name"]), text(plugin["source"]), state(plugin), enablement(plugin),
          overrideText(plugin),
        ] + counts(plugin)))
  }
  for stored in objects(result["unmatchedOverrides"]) {
    print(
      row(
        [text(stored["name"]), text(stored["catalogStatus"]), "-", enablement(stored)]
          + Array(repeating: "-", count: 6)))
  }
}

func printHarnessRoleList(_ result: [String: Any]) {
  warnIfIncomplete(result)
  for role in objects(result["roles"]) {
    let priority = role["priority"] as? [String: Any] ?? [:]
    print(
      row([
        text(role["name"]), text(role["source"]), state(role), overrideText(role),
        chainText(priority["effective"]), text(priority["source"]), text(role["description"]),
      ]))
  }
}

func printHarnessPriorityList(_ result: [String: Any]) {
  warnIfIncomplete(result)
  let global = result["default"] as? [String: Any] ?? [:]
  print(priorityRow("default", "-", global))
  for role in objects(result["roles"]) {
    print(priorityRow(text(role["role"]), text(role["catalogStatus"]), role))
  }
}

private func priorityRow(_ name: String, _ status: String, _ priority: [String: Any]) -> String {
  row([
    name, status, chainText(priority["effective"]), text(priority["source"]),
    chainText(priority["global"]), overrideChainText(priority["workspaceOverride"]),
  ])
}

func printHarnessTrustList(_ result: [String: Any]) {
  for repository in objects(result["repositories"]) {
    print(row([text(repository["kind"]), text(repository["path"]), text(repository["trustedAt"])]))
  }
}

// MARK: - 変更

func printHarnessPluginChange(_ result: [String: Any], action: String) {
  let plugin = text(result["plugin"])
  let scope = scopeLabel(result)
  switch action {
  case "unset":
    let effective = flag(result["enabled"]) ? "enabled" : "disabled"
    print("unset: \(plugin) [\(scope)] (effective: \(effective))")
  default:
    print("ok: \(plugin) \(action == "enable" ? "enabled" : "disabled") [\(scope)]")
  }
}

/// `chain` は送った候補列（`nil` は解除）。
func printHarnessPriorityChange(_ result: [String: Any], chain: [[String: Any]]?) {
  let target = result["role"].map { "role \(text($0))" } ?? "default"
  let scope = scopeLabel(result)
  guard let chain else {
    print("unset: \(target) [\(scope)]")
    return
  }
  print("ok: \(target) = \(chain.isEmpty ? "(empty)" : chainText(chain)) [\(scope)]")
}

func printHarnessTrustRevoke(_ result: [String: Any], path: String) {
  let scope = (result["scope"] as? [String: Any]).map {
    "\(text($0["kind"])) \(text($0["path"]))"
  }
  if flag(result["revoked"]) {
    print("revoked: \(scope ?? tsvCell(path))")
    if let still = result["stillTrustedScope"] as? [String: Any] {
      let kind = text(still["kind"])
      let stillPath = text(still["path"])
      print(
        "still trusted: \(kind) \(stillPath) (revoke it with: orb harness trust revoke \(stillPath) --kind \(kind))"
      )
    }
  } else {
    print("not trusted: \(scope ?? tsvCell(path))")
  }
}
