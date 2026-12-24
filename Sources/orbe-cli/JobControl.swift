import Foundation
import OrbeJobCore

// ジョブとカレンダーのコマンドの、制御 API の呼び出しと出力。値は `JSONValue` で扱う——`JSONSerialization` は、
// 定義の小数を近い別の値にする。

/// control を叩き、成功なら result を返す。失敗の出力と終了コードは `callOrExit` と同じ。
func callJobOrExit(_ method: String, _ params: [String: JSONValue]) -> [String: JSONValue] {
  valueOrExit(jobRequest(method, params))
}

private func jobRequest(
  _ method: String, _ params: [String: JSONValue]
) -> RPCResult<[String: JSONValue]> {
  let request = JSONValue.object([
    "jsonrpc": .string("2.0"), "id": .number(1), "method": .string(method),
    "params": .object(params),
  ])
  let line: Data
  do { line = try exchange(encoded(request, [])) } catch { return .transport(error.message) }
  guard let response = try? JSONValue(json: line, outerNest: JSONValue.messageNest) else {
    return .transport("invalid response")
  }
  if let error = response["error"] {
    return .rpcError(
      code: error["code"]?.integer ?? -32000, message: error["message"]?.text ?? "control error")
  }
  guard case .object(let result)? = response["result"] else {
    return .transport("invalid response")
  }
  return .ok(result)
}

private func encoded(_ value: JSONValue, _ format: JSONEncoder.OutputFormatting) -> Data {
  let encoder = JSONEncoder()
  encoder.outputFormatting = format.union(.withoutEscapingSlashes)
  do { return try encoder.encode(value) } catch {
    preconditionFailure("JSON にできない値は無い: \(error)")
  }
}

func printJSON(_ value: JSONValue) {
  FileHandle.standardOutput.write(encoded(value, [.prettyPrinted, .sortedKeys]) + [0x0A])
}

/// `--json` なら result をそのまま、そうでなければ `render` で人向けに出して終わる。
func respond(
  _ result: [String: JSONValue], _ render: ([String: JSONValue]) -> Void
) -> Never {
  if wantJSON { printJSON(.object(result)) } else { render(result) }
  exit(0)
}

/// `<group>` 直下の操作へ振り分ける。操作が無ければ usage（exit 2）、`--help` は exit 0。
func commandGroup(
  _ args: [String], _ group: String, _ actions: [String: ([String]) -> Never], _ usage: String
) -> Never {
  guard let action = args.first else { usageExit(usage, 2) }
  if let run = actions[action] { run(Array(args.dropFirst())) }
  if hasHelp([action]) { usageExit(usage, 0) }
  usageDie("unknown \(group) command: \(action)")
}

func usageExit(_ usage: String, _ status: Int32) -> Never {
  print(usage)
  exit(status)
}

// MARK: - 値

extension JSONValue {
  subscript(_ key: String) -> JSONValue? {
    if case .object(let fields) = self { fields[key] } else { nil }
  }

  var text: String? { if case .string(let value) = self { value } else { nil } }

  var flag: Bool? { if case .bool(let value) = self { value } else { nil } }

  var integer: Int? { if case .number(let value) = self { Int(value.description) } else { nil } }

  var elements: [JSONValue] { if case .array(let values) = self { values } else { [] } }
}

/// タブ区切りの 1 行。無い値は `-` にする。
func printRow(_ cells: [String?]) {
  print(cells.map { $0.map(tsvCell) ?? "-" }.joined(separator: "\t"))
}

// MARK: - 宛先

/// 既にあるジョブのワークスペース。`--workspace` → `ORBE_TAB` のタブがあるワークスペース → `ORBE_JOB_WORKSPACE` の順に決める。
/// `ORBE_JOB_WORKSPACE` は、Orbe がジョブのコマンドに渡す。
func resolveJobWorkspace(_ token: String?) -> JSONValue {
  if let token { return .string(resolveWorkspaceId(token)) }
  if let id = currentTabWorkspaceId() ?? jobWorkspaceId() { return .string(id) }
  usageDie("no workspace in context — pass --workspace <id|current> (see: orb ws list)")
}

private func currentTabWorkspaceId() -> String? {
  guard let tab = resolveCurrentTab() else { return nil }
  let tabs = (callOrExit("list_tabs", [:]) as? [String: Any])?["tabs"] as? [[String: Any]] ?? []
  return tabs.first { $0["tabId"] as? Int == tab }?["workspaceId"] as? String
}

private func jobWorkspaceId() -> String? {
  ProcessInfo.processInfo.environment["ORBE_JOB_WORKSPACE"].flatMap(UUID.init(uuidString:))?
    .uuidString
}
