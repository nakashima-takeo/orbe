import Foundation
import OrbeSessionLog

var wantJSON = false

func printJSON(_ value: Any) {
  guard
    let data = try? JSONSerialization.data(
      withJSONObject: value, options: [.prettyPrinted, .sortedKeys]),
    let s = String(data: data, encoding: .utf8)
  else { return }
  print(s)
}

func stderrLine(_ message: String) {
  FileHandle.standardError.write(Data((message + "\n").utf8))
}

func writeRaw(_ text: String) {
  FileHandle.standardOutput.write(Data(text.utf8))
}

func tsvCell(_ s: String) -> String {
  var scalars = String.UnicodeScalarView()
  for scalar in s.unicodeScalars {
    let breaks =
      scalar.properties.generalCategory == .control || CharacterSet.newlines.contains(scalar)
      || (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value)
    scalars.append(breaks ? " " : scalar)
  }
  return String(scalars)
}

func usageDie(_ message: String) -> Never {
  stderrLine("error: \(message)")
  exit(2)
}

func transportDie(_ message: String) -> Never {
  if wantJSON {
    printJSON(["error": ["code": -1, "message": message]])
  } else {
    stderrLine(message)
  }
  exit(1)
}

func display(_ value: Any) -> String {
  if let n = value as? NSNumber {
    if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
    return n.stringValue
  }
  if value is NSNull { return "(unset)" }
  if let s = value as? String { return s }
  return String(describing: value)
}

func timedOutDie(_ result: Any) -> Never {
  if wantJSON { printJSON(result) } else { stderrLine("timed out") }
  exit(124)
}

func commandGroup(
  _ args: [String], _ group: String?, _ actions: [String: ([String]) -> Never],
  _ usage: String
) -> Never {
  guard let action = args.first else { usageExit(usage, 2) }
  if let run = actions[action] { run(Array(args.dropFirst())) }
  if isHelpFlag(action) { usageExit(usage, 0) }
  let label = group.map { "unknown \($0) command" } ?? "unknown command"
  usageDie("\(label): \(action)")
}

private func isHelpFlag(_ arg: String) -> Bool { arg == "--help" || arg == "-h" }

private func hasHelp(_ args: [String]) -> Bool { args.contains(where: isHelpFlag) }

private func usageExit(_ usage: String, _ status: Int32) -> Never {
  print(usage)
  exit(status)
}

func callOrExit(_ method: String, _ params: [String: Any]) -> Any {
  valueOrExit(controlRequest(method: method, params: params))
}

func valueOrExit<Value>(_ response: RPCResult<Value>) -> Value {
  switch response {
  case .ok(let result):
    return result
  case .rpcError(let code, let message):
    if wantJSON {
      printJSON(["error": ["code": code, "message": message]])
    } else {
      stderrLine("error \(code): \(message)")
    }
    exit(1)
  case .transport(let message):
    transportDie(message)
  }
}

func configRowOrDie(_ key: String, _ params: [String: Any] = [:]) -> [String: Any] {
  let settings =
    (callOrExit("config_list", params) as? [String: Any])?["settings"] as? [[String: Any]] ?? []
  guard let row = settings.first(where: { $0["key"] as? String == key }) else {
    usageDie("unknown config key: \(key)")
  }
  return row
}

func parseBool(_ s: String) -> Bool? {
  switch s.lowercased() {
  case "true", "on", "1": return true
  case "false", "off", "0": return false
  default: return nil
  }
}

private func takeSingleOption(_ args: inout [String], _ name: String, requires label: String)
  -> String?
{
  guard let i = args.firstIndex(of: name) else { return nil }
  guard i + 1 < args.count, !args[i + 1].hasPrefix("-"),
    !args[i + 1].trimmingCharacters(in: .whitespaces).isEmpty
  else {
    usageDie("\(name) requires \(label)")
  }
  let value = args[i + 1]
  args.removeSubrange(i...(i + 1))
  return value
}

func takeOption(_ args: inout [String], _ name: String, requires label: String) -> String? {
  guard let value = takeSingleOption(&args, name, requires: label) else { return nil }
  if args.contains(name) { usageDie("unknown option: \(name)") }
  return value
}

func takeOptions(_ args: inout [String], _ name: String, requires label: String) -> [String] {
  var out: [String] = []
  while let value = takeSingleOption(&args, name, requires: label) { out.append(value) }
  return out
}

func takeIntOption(
  _ args: inout [String], _ name: String, requires label: String, atLeast minimum: Int = 1
) -> Int? {
  guard let raw = takeOption(&args, name, requires: label) else { return nil }
  guard let n = Int(raw), n >= minimum else { usageDie("\(name) requires \(label)") }
  return n
}

func absolutePath(_ path: String) -> String {
  let expanded = (path as NSString).expandingTildeInPath
  guard !(expanded as NSString).isAbsolutePath else { return expanded }
  return URL(fileURLWithPath: expanded).standardizedFileURL.path
}

func takeDirectory(_ args: inout [String]) -> String? {
  takeOption(&args, "--dir", requires: "a <path> value").map(absolutePath)
}

func requireTextSource(text: String?, useStdin: Bool, verb: String) {
  if text != nil && useStdin { usageDie("pass only one of --text / --stdin") }
  guard text != nil || useStdin else { usageDie("\(verb) requires --text or --stdin") }
}

func readStdinText() -> String {
  let data = FileHandle.standardInput.readDataToEndOfFile()
  guard !data.isEmpty else { usageDie("--stdin got no input") }
  guard let decoded = String(data: data, encoding: .utf8) else {
    usageDie("--stdin is not valid UTF-8")
  }
  return decoded
}

func takeFlag(_ args: inout [String], _ name: String) -> Bool {
  guard let i = args.firstIndex(of: name) else { return false }
  args.remove(at: i)
  return true
}

enum WorkspaceTarget {
  case none
  case active
  case token(String)

  func resolveWorkspaceIdIfExplicit() -> String? {
    if case .token(let token) = self { return resolveWorkspaceId(token) }
    return nil
  }
}

private func isWorkspaceToken(_ token: String) -> Bool {
  UUID(uuidString: token) != nil || token == "current"
}

func takeWorkspaceToken(_ args: inout [String]) -> String? {
  guard let token = takeOption(&args, "--workspace", requires: "an <id>") else { return nil }
  guard isWorkspaceToken(token) else { usageDie("invalid workspace id: \(token)") }
  return token
}

func finishArgs(_ args: [String], positionals: Int, help usage: String) {
  checkArgs(args, positionals: positionals, help: usage, dashOK: 0, excessMessage: nil)
}

func finishConfigArgs(
  _ args: inout [String], positionals: Int, help usage: String, dashOK: Int = 0
) -> WorkspaceTarget {
  var bareCandidate: String?
  let target: WorkspaceTarget
  if let i = args.firstIndex(of: "--workspace") {
    let candidate = (i + 1 < args.count && !args[i + 1].hasPrefix("-")) ? args[i + 1] : nil
    if let candidate, isWorkspaceToken(candidate) {
      args.removeSubrange(i...(i + 1))
      target = .token(candidate)
    } else {
      args.remove(at: i)
      bareCandidate = candidate
      target = .active
    }
    if args.contains("--workspace") { usageDie("unknown option: --workspace") }
  } else {
    target = .none
  }
  checkArgs(
    args, positionals: positionals, help: usage, dashOK: dashOK,
    excessMessage: bareCandidate.map { "invalid workspace id: \($0)" })
  return target
}

private func checkArgs(
  _ args: [String], positionals: Int, help usage: String, dashOK: Int, excessMessage: String?
) {
  if hasHelp(args) { usageExit(usage, 0) }
  if let flag = args.dropFirst(dashOK).first(where: { $0.hasPrefix("-") }) {
    usageDie("unknown option: \(flag)")
  }
  if args.count > positionals {
    usageDie(excessMessage ?? "unexpected argument: \(args[positionals])")
  }
}

func parseSinceOrDie(_ raw: String, now: Date = Date()) -> Date {
  if let unit = raw.last, let n = Int(raw.dropLast()), n > 0 {
    switch unit {
    case "m": return now.addingTimeInterval(-Double(n) * 60)
    case "h": return now.addingTimeInterval(-Double(n) * 3600)
    case "d": return now.addingTimeInterval(-Double(n) * 86400)
    default: break
    }
  }
  guard let parsed = SessionEvent.parseISO8601(raw) else {
    usageDie("--since requires an ISO 8601 time (e.g. 2026-09-06T10:32:37Z) or <n>m|h|d")
  }
  return parsed
}

func parseISOOrDie(_ raw: String, flag: String) -> String {
  guard let parsed = SessionEvent.parseISO8601(raw) else {
    usageDie("\(flag) requires an ISO 8601 time (e.g. 2026-09-06T10:32:37Z)")
  }
  return SessionEvent.iso8601(parsed)
}

func resolveTabArg(_ args: [String]) -> Int? {
  if let first = args.first {
    guard let id = Int(first) else { usageDie("invalid tab id: \(first)") }
    return id
  }
  return context.resolveCurrentTab()
}

func tabContextDie() -> Never {
  usageDie("no tab in context — pass a tab id (see: orb tab list)")
}

func activeWorkspaceId() -> String {
  let result = callOrExit("list_workspaces", [:])
  guard
    let list = (result as? [String: Any])?["workspaces"] as? [[String: Any]],
    let active = list.first(where: { $0["active"] as? Bool == true }),
    let id = active["id"] as? String
  else {
    transportDie("no active workspace")
  }
  return id
}

func resolveWorkspaceId(_ arg: String) -> String {
  if arg == "current" { return activeWorkspaceId() }
  guard let id = UUID(uuidString: arg) else { usageDie("invalid workspace id: \(arg)") }
  return id.uuidString
}
