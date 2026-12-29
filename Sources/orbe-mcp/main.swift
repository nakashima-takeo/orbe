import Darwin
import Foundation
import OrbeControlClient
import OrbeJobCore
import OrbePaths
import OrbeProcess

if CommandLine.arguments.dropFirst().first == "--relay" {
  runRelay(arguments: Array(CommandLine.arguments.dropFirst()))
}

let controlSocket = OrbePaths.controlSocket()
let jobWorkspaceId = JobEnvironmentName.workspaceId(in: ProcessInfo.processInfo.environment)

let servesTools =
  CommandLine.arguments.dropFirst().first.map {
    InvokerGate.admitsCaller(agent: $0, as: .mcpServer)
  } ?? true
let servedTools: [[String: Any]] = servesTools ? tools : []
let servedToolNames = Set(servedTools.compactMap { $0["name"] as? String })

enum ControlResult {
  case ok(JSONValue)
  case err(String)
}

func controlRequest(method: String, params: JSONValue) -> ControlResult {
  let destination = controlSocket?.resolvedForRequest()
  var request: [String: JSONValue] = [
    "jsonrpc": .string("2.0"), "id": .number(1), "method": .string(method), "params": params,
  ]
  if jobWorkspaceId != nil, destination?.isEnclosingInstance == true {
    request["fromJob"] = .bool(true)
  }
  let line: Data
  do {
    let data = Data(JSONValue.object(request).compactText.utf8)
    line = try ControlClient.exchange(data, withSocketAt: destination?.path ?? "") {
      destination?.isCurrent == true
    }
  } catch { return .err(error.message) }
  guard let response = try? JSONValue(json: line, outerNest: JSONValue.messageNest) else {
    return .err("invalid response")
  }
  if let error = response["error"] {
    guard case .string(let message)? = error["message"] else { return .err("control error") }
    return .err(message)
  }
  return .ok(response["result"] ?? .object([:]))
}

let output = NSLock()
let callsInBackground = DispatchGroup()

func send(_ obj: [String: Any]) {
  guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
    let line = String(data: data, encoding: .utf8)
  else { return }
  output.withLock {
    print(line)
    fflush(stdout)
  }
}

func reply(id: Any, result: [String: Any]) {
  send(["jsonrpc": "2.0", "id": id, "result": result])
}

func replyError(id: Any, code: Int, message: String) {
  send(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
}

func reply(id: Any, text: String, isError: Bool) {
  var result: [String: Any] = ["content": [["type": "text", "text": text]]]
  if isError { result["isError"] = true }
  reply(id: id, result: result)
}

func handle(_ message: [String: Any], line: Data) {
  let method = message["method"] as? String ?? ""
  let id = message["id"]

  switch method {
  case "initialize":
    guard let id else { return }
    let version =
      (message["params"] as? [String: Any])?["protocolVersion"] as? String ?? "2025-06-18"
    var result: [String: Any] = [
      "protocolVersion": version,
      "capabilities": ["tools": [String: Any]()],
      "serverInfo": ["name": "orbe", "version": "0.1.0"],
    ]
    if servesTools { result["instructions"] = instructions }
    reply(id: id, result: result)

  case "tools/list":
    guard let id else { return }
    reply(id: id, result: ["tools": servedTools])

  case "tools/call":
    guard let id else { return }
    let params = message["params"] as? [String: Any] ?? [:]
    guard let name = params["name"] as? String, servedToolNames.contains(name) else {
      replyError(id: id, code: -32602, message: "unknown tool")
      return
    }
    let arguments: JSONValue
    do { arguments = try callArguments(line) } catch {
      return reply(id: id, text: "invalid arguments: \(error.reason)", isError: true)
    }
    if waitOnlyTools.contains(name) {
      callsInBackground.enter()
      Thread.detachNewThread {
        call(name, arguments, id: id)
        callsInBackground.leave()
      }
    } else {
      call(name, arguments, id: id)
    }

  case "ping":
    if let id { reply(id: id, result: [:]) }

  default:
    if let id { replyError(id: id, code: -32601, message: "method not found: \(method)") }
  }
}

func call(_ name: String, _ arguments: JSONValue, id: Any) {
  switch controlRequest(method: name, params: arguments) {
  case .ok(let value): reply(id: id, text: value.indentedText, isError: false)
  case .err(let message): reply(id: id, text: message, isError: true)
  }
}

func callArguments(_ line: Data) throws(JSONReadError) -> JSONValue {
  let message = try JSONValue(json: line, outerNest: JSONValue.messageNest + 1)
  guard let arguments = message["params"]?["arguments"], arguments != .null else {
    return .object([:])
  }
  return arguments
}

while let line = readLine(strippingNewline: true) {
  if line.isEmpty { continue }
  guard let data = line.data(using: .utf8),
    let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
  else { continue }
  handle(message, line: data)
}
callsInBackground.wait()
