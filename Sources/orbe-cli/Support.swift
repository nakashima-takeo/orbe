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

func callOrExit(_ method: String, _ params: [String: Any]) -> Any {
  switch controlRequest(method: method, params: params) {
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

func hasHelp(_ args: [String]) -> Bool { args.contains("--help") || args.contains("-h") }

func takeOption(_ args: inout [String], _ name: String, requires label: String) -> String? {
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

func takeOptions(_ args: inout [String], _ name: String, requires label: String) -> [String] {
  var out: [String] = []
  while let value = takeOption(&args, name, requires: label) { out.append(value) }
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
  case id(String)
}

func takeWorkspaceTarget(_ args: inout [String], positionals: Int) -> WorkspaceTarget {
  guard let i = args.firstIndex(of: "--workspace") else { return .none }
  let candidate = (i + 1 < args.count && !args[i + 1].hasPrefix("-")) ? args[i + 1] : nil
  if let candidate, let id = workspaceIdIfResolvable(candidate) {
    args.removeSubrange(i...(i + 1))
    return .id(id)
  }
  args.remove(at: i)
  if let candidate, args.count > positionals { usageDie("invalid workspace id: \(candidate)") }
  return .active
}

func takeWorkspaceId(_ args: inout [String]) -> String? {
  guard let token = takeOption(&args, "--workspace", requires: "an <id>") else { return nil }
  guard let id = workspaceIdIfResolvable(token) else { usageDie("invalid workspace id: \(token)") }
  return id
}

func rejectLeftovers(_ args: [String], positionals: Int, dashOK: Int = 0) {
  if let flag = args.dropFirst(dashOK).first(where: { $0.hasPrefix("-") }) {
    usageDie("unknown option: \(flag)")
  }
  if args.count > positionals {
    usageDie("unexpected argument: \(args[positionals])")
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

func workspaceIdIfResolvable(_ token: String) -> String? {
  if let id = UUID(uuidString: token) { return id.uuidString }
  if token == "current" { return activeWorkspaceId() }
  return nil
}

func resolveCurrentTab() -> Int? {
  ProcessInfo.processInfo.environment["ORBE_TAB"].flatMap(Int.init)
}

func resolveTabArg(_ args: [String]) -> Int? {
  if let first = args.first {
    guard let id = Int(first) else { usageDie("invalid tab id: \(first)") }
    return id
  }
  return resolveCurrentTab()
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
  guard let id = workspaceIdIfResolvable(arg) else { usageDie("invalid workspace id: \(arg)") }
  return id
}

func usageBlock(_ lines: [String]) -> String {
  lines.map { "  " + $0 }.joined(separator: "\n")
}

private let allUsageLines =
  configUsageLines + wsUsageLines + tabUsageLines + agentUsageLines + sessionUsageLines
  + waitUsageLines + harnessUsageLines

let topUsage = """
  orb — configure and control the running Orbe instance

  USAGE:
  \(usageBlock(allUsageLines))

  COMMON FLAGS:
    --json              machine-readable JSON output (read commands / errors)
    --workspace [<id>]  target a workspace. bare --workspace means the active
                        one and is config-only; every other command that takes
                        the flag requires an explicit <id|current>, and the
                        USAGE lines above show which ones do
    --dir <path>        root/working directory (see the USAGE lines above). a
                        relative path is resolved from the current directory
    --cmd "…"           command to run in the new tab (tab new)

  A workspace <id> is an id from `orb ws list` (letter case does not matter).
  tab commands default to the current tab via ORBE_TAB. Outside a Orbe tab,
  pass an explicit id (see: orb tab list). wait is not a tab command and never
  falls back to ORBE_TAB — omitting <tab> watches every tab.
  Resolves the target instance from ORBE_STATE_DIR / ORBE_SOCK. Run inside a
  Orbe tab, or the control socket must be reachable; otherwise exits non-zero.
  Every --json result that comes straight from control carries seq, the
  event-history position at that moment; pass it to `orb wait --after` to catch
  events that happen right after. Two exceptions have no seq: `config get`
  prints a single row extracted from config_list, and `session closed` is a
  view the CLI derives from session_log and list_tabs.
  Exit codes: 0 success, 2 usage error, 1 RPC/connection error (also session
  restore when an id is unknown), 124 timed out (wait / agent prompt / agent
  spawn / agent resume), 3 agent prompt: agent is waiting for input,
  4 agent prompt: agent session ended.
  """
