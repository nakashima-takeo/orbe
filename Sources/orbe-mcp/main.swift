import Darwin
import Foundation
import OrbePaths
import OrbeProcess

if CommandLine.arguments.dropFirst().first == "--relay" {
  runRelay(arguments: Array(CommandLine.arguments.dropFirst()))
}

let socketPath: String = OrbePaths.controlSocketPath() ?? ""

let servesTools =
  CommandLine.arguments.dropFirst().first.map {
    InvokerGate.admitsCaller(agent: $0, as: .mcpServer)
  } ?? true
let servedTools: [[String: Any]] = servesTools ? tools : []
let servedToolNames = Set(servedTools.compactMap { $0["name"] as? String })

enum ControlResult {
  case ok(Any)
  case err(String)
}

func connectControl() -> Int32? {
  connectUnixSocket(path: socketPath)
}

func writeAll(_ fd: Int32, _ data: Data) -> Bool {
  data.withUnsafeBytes { raw -> Bool in
    var sent = 0
    let base = raw.bindMemory(to: UInt8.self).baseAddress!
    while sent < data.count {
      let n = write(fd, base + sent, data.count - sent)
      if n <= 0 { return false }
      sent += n
    }
    return true
  }
}

func readResponseLine(_ fd: Int32) -> Data {
  var buf = Data()
  var byte: UInt8 = 0
  while read(fd, &byte, 1) > 0 {
    if byte == 0x0A { break }
    buf.append(byte)
  }
  return buf
}

func controlRequest(method: String, params: [String: Any]) -> ControlResult {
  guard let fd = connectControl() else {
    return .err("Orbe not running (cannot connect \(socketPath))")
  }
  defer { close(fd) }

  let req: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": method, "params": params]
  guard var data = try? JSONSerialization.data(withJSONObject: req) else {
    return .err("encode failed")
  }
  data.append(0x0A)
  guard writeAll(fd, data) else { return .err("write failed") }

  let buf = readResponseLine(fd)
  guard let obj = try? JSONSerialization.jsonObject(with: buf) as? [String: Any] else {
    return .err("invalid response")
  }
  if let err = obj["error"] as? [String: Any] {
    return .err(err["message"] as? String ?? "control error")
  }
  return .ok(obj["result"] ?? [:])
}

func send(_ obj: [String: Any]) {
  guard let data = try? JSONSerialization.data(withJSONObject: obj),
    let line = String(data: data, encoding: .utf8)
  else { return }
  print(line)
  fflush(stdout)
}

func reply(id: Any, result: [String: Any]) {
  send(["jsonrpc": "2.0", "id": id, "result": result])
}

func replyError(id: Any, code: Int, message: String) {
  send(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
}

func handle(_ message: [String: Any]) {
  let method = message["method"] as? String ?? ""
  let id = message["id"]

  switch method {
  case "initialize":
    guard let id else { return }
    let version =
      (message["params"] as? [String: Any])?["protocolVersion"] as? String ?? "2025-06-18"
    reply(
      id: id,
      result: [
        "protocolVersion": version,
        "capabilities": ["tools": [String: Any]()],
        "serverInfo": ["name": "orbe", "version": "0.1.0"],
      ])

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
    let args = params["arguments"] as? [String: Any] ?? [:]
    switch controlRequest(method: name, params: args) {
    case .ok(let value):
      reply(id: id, result: ["content": [["type": "text", "text": jsonText(value)]]])
    case .err(let err):
      reply(
        id: id,
        result: ["content": [["type": "text", "text": err]], "isError": true])
    }

  case "ping":
    if let id { reply(id: id, result: [:]) }

  default:
    if let id { replyError(id: id, code: -32601, message: "method not found: \(method)") }
  }
}

func jsonText(_ value: Any) -> String {
  guard JSONSerialization.isValidJSONObject(value),
    let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted]),
    let s = String(data: data, encoding: .utf8)
  else { return String(describing: value) }
  return s
}

while let line = readLine(strippingNewline: true) {
  if line.isEmpty { continue }
  guard let data = line.data(using: .utf8),
    let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
  else { continue }
  handle(message)
}
