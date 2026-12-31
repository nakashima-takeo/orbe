import Foundation

private func text(_ value: Any?) -> String {
  guard let value, !(value is NSNull) else { return "-" }
  let rendered = tsvCell(display(value))
  return rendered.isEmpty ? "-" : rendered
}

private func objects(_ value: Any?) -> [[String: Any]] { value as? [[String: Any]] ?? [] }

private func flag(_ value: Any?) -> Bool { value as? Bool == true }

private func state(_ element: [String: Any]) -> String {
  if let validity = element["validity"] as? String, validity != "valid" { return text(validity) }
  return flag(element["active"]) ? "active" : "inactive"
}

private func overrideText(_ element: [String: Any]) -> String {
  let status = element["overrideStatus"] as? String
  return status == nil || status == "none" ? "-" : text(status)
}

private func connectedName(_ server: [String: Any]) -> String {
  guard let connected = server["connectedName"] as? String, connected != server["name"] as? String
  else { return "-" }
  return "as:\(text(connected))"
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
  if repository["trustedBy"] as? String == "workspace" { return "trusted (\(label), workspace)" }
  return "trusted (\(label), since \(text(repository["trustedAt"])))"
}

private func counts(_ plugin: [String: Any]) -> [String] {
  let diagnostics =
    objects(plugin["diagnostics"])
    + objects(plugin["sectionDiagnostics"]).compactMap { $0["diagnostic"] as? [String: Any] }
    + ["skills", "agents", "mcpServers", "hooks"].flatMap { objects(plugin[$0]) }
    .flatMap { objects($0["diagnostics"]) }
  let notes = diagnostics.filter { $0["severity"] as? String == "note" }.count
  let names = { (key: String) in
    Set(objects(plugin[key]).compactMap { $0["name"] as? String }).count
  }
  return [
    "skills:\(names("skills"))", "agents:\(names("agents"))",
    "mcp:\(objects(plugin["mcpServers"]).count)", "hooks:\(objects(plugin["hooks"]).count)",
    "diag:\(diagnostics.count - notes)", "notes:\(notes)",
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
    row([
      "skill", text($0["name"]), state($0), overrideText($0), text($0["relativePath"]),
      text($0["description"]),
    ])
  }
  let agents = objects(package["agents"]).map {
    row([
      "agent", text($0["name"]), state($0), overrideText($0),
      text($0["relativePath"]), flag($0["hasInstructions"]) ? "instructions" : "-",
      text($0["description"]),
    ])
  }
  let servers = objects(package["mcpServers"]).map {
    row([
      "mcp", text($0["name"]), state($0), text(($0["transport"] as? [String: Any])?["type"]),
      overrideText($0), connectedName($0),
    ])
  }
  let hooks = objects(package["hooks"]).map {
    row([
      "hook", text($0["event"]), state($0), text(($0["command"] as? [String: Any])?["value"]),
    ])
  }
  return (skills + agents + servers + hooks).map { indent + $0 }
}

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
      ("skills", "skills"), ("agents", "agents"), ("mcpServers", "mcp"), ("hooks", "hooks"),
    ]
    for (key, section) in sections {
      for element in objects(package[key]) {
        let name: Any? =
          key == "skills" || key == "agents"
          ? "\(text(element["name"])) (\(text(element["relativePath"])))"
          : element["name"] ?? element["event"]
        for diagnostic in objects(element["diagnostics"]) {
          add(
            diagnostic, source: element["source"], plugin: plugin, section: section,
            name: name)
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

func printHarnessPluginList(_ result: [String: Any]) {
  warnIfIncomplete(result)
  for plugin in objects(result["plugins"]) {
    print(
      row(
        [
          text(plugin["name"]), text(plugin["source"]), state(plugin), enablement(plugin),
          overrideText(plugin),
        ] + counts(plugin) + [pluginSource(plugin)]))
  }
  for stored in objects(result["unmatchedOverrides"]) {
    print(
      row(
        [text(stored["name"]), text(stored["catalogStatus"]), "-", enablement(stored)]
          + Array(repeating: "-", count: 8)))
  }
}

private func shortCommit(_ value: Any?) -> String { String(text(value).prefix(7)) }

private func pluginSource(_ plugin: [String: Any]) -> String {
  guard let registration = plugin["registration"] as? [String: Any] else { return "-" }
  if registration["kind"] as? String == "local" { return "local:\(text(registration["path"]))" }
  let source =
    "github:\(text(registration["repository"]))@\(shortCommit(registration["commit"]))"
    + " auto:\(flag(registration["autoUpdate"]) ? "on" : "off")"
  guard let error = (registration["lastCheck"] as? [String: Any])?["error"] else { return source }
  return "\(source) failed:\(text(error))"
}

func printHarnessPluginRegistration(_ result: [String: Any]) {
  if let selection = result["selectionRequired"] as? [String: Any] {
    stderrLine("error: this repository has several plugins; pass --plugin <name> for each one")
    for plugin in objects(selection["plugins"]) {
      stderrLine(
        "  "
          + row([
            text(plugin["name"]), flag(plugin["selectable"]) ? "-" : text(plugin["reason"]),
            text(plugin["description"]),
          ]))
    }
    return
  }
  for plugin in objects(result["registered"]) {
    print("registered: \(row([text(plugin["plugin"]), pluginSource(plugin)]))")
  }
  for plugin in objects(result["failed"]) {
    stderrLine("failed: \(row([text(plugin["plugin"]), text(plugin["reason"])]))")
  }
}

func printHarnessPluginUpdate(_ result: [String: Any]) {
  let plugin = text(result["plugin"])
  let commit = shortCommit(result["commit"])
  print(
    flag(result["updated"])
      ? "updated: \(plugin) \(shortCommit(result["previousCommit"])) -> \(commit)"
      : "up to date: \(plugin) \(commit)")
}

func printHarnessAgentList(_ result: [String: Any]) {
  warnIfIncomplete(result)
  for agent in objects(result["agents"]) {
    print(
      row([
        text(agent["name"]), text(agent["source"]), state(agent), overrideText(agent),
        text(agent["relativePath"]), text(agent["description"]),
      ]))
  }
}

func printHarnessPriorityList(_ result: [String: Any]) {
  for (index, candidate) in objects(result["chain"]).enumerated() {
    print(
      row([
        String(index + 1), text(candidate["cli"]), text(candidate["model"]),
        text(candidate["note"]),
      ]))
  }
}

private func candidateLabel(_ candidate: [String: Any]) -> String {
  "\(text(candidate["cli"])):\(text(candidate["model"]))"
}

func printHarnessPrioritySet(_ result: [String: Any]) {
  let chain = objects(result["chain"]).map(candidateLabel)
  print(chain.isEmpty ? "unset: priority" : "ok: \(chain.joined(separator: ","))")
}

func printHarnessPriorityNote(_ result: [String: Any], candidate: [String: Any]) {
  let label = candidateLabel(candidate)
  let stored = objects(result["chain"]).first { candidateLabel($0) == label }
  guard let note = stored?["note"] else {
    print("cleared: \(label)")
    return
  }
  print("ok: \(row([label, text(note)]))")
}

func printHarnessTrustList(_ result: [String: Any]) {
  for repository in objects(result["repositories"]) {
    print(row([text(repository["kind"]), text(repository["path"]), text(repository["trustedAt"])]))
  }
}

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

func printHarnessTrustRevoke(_ result: [String: Any], path: String) {
  let scope = (result["scope"] as? [String: Any]).map {
    "\(text($0["kind"])) \(text($0["path"]))"
  }
  let still = result["stillTrustedScope"] as? [String: Any]
  if flag(result["revoked"]) {
    print("revoked: \(scope ?? tsvCell(path))")
  } else if still == nil {
    print("not trusted: \(scope ?? tsvCell(path))")
  }
  if let still { print("still trusted: \(stillTrustedText(still))") }
}

private func stillTrustedText(_ still: [String: Any]) -> String {
  let kind = text(still["kind"])
  let path = text(still["path"])
  let reason =
    still["trustedBy"] as? String == "workspace"
    ? "it is the location of a workspace"
    : "revoke it with: orb harness trust revoke \(path) --kind \(kind)"
  return "\(kind) \(path) (\(reason))"
}
