import Foundation
import OrbeControlClient
import OrbeJobCore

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
  do {
    line = try ControlClient.exchange(
      Data(request.compactText.utf8), withSocketAt: socketPath)
  } catch { return .transport(error.message) }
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

func printJSON(_ value: JSONValue) {
  FileHandle.standardOutput.write(Data((value.indentedText + "\n").utf8))
}

func respond(
  _ result: [String: JSONValue], _ render: ([String: JSONValue]) -> Void
) -> Never {
  if wantJSON { printJSON(.object(result)) } else { render(result) }
  exit(0)
}

struct DocumentSource {
  let file: String?
  let useStdin: Bool
}

func takeDocumentSource(_ args: inout [String]) -> DocumentSource {
  DocumentSource(
    file: takeOption(&args, "--file", requires: "a <path> value"),
    useStdin: takeFlag(&args, "--stdin"))
}

func readDocument(_ source: DocumentSource, verb: String) -> JSONValue {
  let name: String
  let data: Data
  switch (source.file, source.useStdin) {
  case (let file?, false):
    name = file
    do { data = try Data(contentsOf: URL(fileURLWithPath: absolutePath(file))) } catch {
      usageDie("cannot read \(file): \(error.localizedDescription)")
    }
  case (nil, true):
    name = "--stdin"
    data = FileHandle.standardInput.readDataToEndOfFile()
  case (nil, false): usageDie("\(verb) requires --file or --stdin")
  case (_?, true): usageDie("pass only one of --file / --stdin")
  }
  do { return try JSONValue(json: data, outerNest: JSONValue.messageNest) } catch {
    usageDie("\(name): \(error.reason)")
  }
}

func printDefinition(_ stored: JSONValue, state: String? = nil) {
  if let version = stored["version"]?.integer {
    stderrLine(
      (["version \(version)", state] as [String?]).compactMap(\.self).joined(separator: ", "))
  }
  if let error = stored["error"]?.text { stderrLine("unreadable: \(error)") }
  if let definition = stored["definition"] { printJSON(definition) }
}

func printIssues(_ label: String, _ issues: JSONValue?) {
  for issue in issues?.elements ?? [] {
    let parts = [label, issue["place"]?.text, issue["reason"]?.text].compactMap(\.self)
    stderrLine(parts.filter { !$0.isEmpty }.joined(separator: ": "))
  }
}

extension JSONValue {
  init(integer: Int) { self = .number(Decimal(integer)) }

  var text: String? { if case .string(let value) = self { value } else { nil } }

  var flag: Bool? { if case .bool(let value) = self { value } else { nil } }

  var integer: Int? { if case .number(let value) = self { Int(value.description) } else { nil } }

  var elements: [JSONValue] { if case .array(let values) = self { values } else { [] } }
}

func printRow(_ cells: [String?]) {
  print(cells.map { $0.map(tsvCell) ?? "-" }.joined(separator: "\t"))
}

func resolveJobWorkspace(_ token: String?) -> JSONValue {
  if let token { return .string(resolveWorkspaceId(token)) }
  if let id = callerWorkspaceId() { return .string(id) }
  usageDie("no workspace in context — pass --workspace <id|current> (see: orb ws list)")
}

func callerWorkspaceId() -> String? { currentTabWorkspaceId() ?? jobWorkspaceId() }

private func currentTabWorkspaceId() -> String? {
  guard let tab = resolveCurrentTab() else { return nil }
  let tabs = (callOrExit("list_tabs", [:]) as? [String: Any])?["tabs"] as? [[String: Any]] ?? []
  return tabs.first { $0["tabId"] as? Int == tab }?["workspaceId"] as? String
}

private func jobWorkspaceId() -> String? {
  ProcessInfo.processInfo.environment[JobEnvironmentName.workspace.rawValue]
    .flatMap(UUID.init(uuidString:))?.uuidString
}
