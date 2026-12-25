import Darwin
import Foundation
import OrbeControlClient
import OrbeJobCore
import OrbePaths
import OrbeProcess

// Orbe 制御チャネルの MCP ブリッジ。MCP(stdio・改行区切り JSON-RPC 2.0) を喋り、
// tools/call を Orbe.app の control.sock（同じく JSON-RPC）へ転送する薄い層。
// ツール定義をここに置くことで、Orbe 本体を再ビルド/再起動せずツールを反復できる。

if CommandLine.arguments.dropFirst().first == "--relay" {
  runRelay(arguments: Array(CommandLine.arguments.dropFirst()))
}

// control.sock の解決は OrbePaths.controlSocketPath() に一本化（GUI 本体・cli と同一実装）。
// ORBE_STATE_DIR 直下・最優先 → ORBE_SOCK → Apple 規定の既定パス。
let socketPath: String = OrbePaths.controlSocketPath() ?? ""

// codex の MCP 定義は第 1 引数に CLI 名を渡す（claude・agy の定義は渡さない）。デーモン経由の codex が起動した
// ブリッジは、受け継いだ環境変数（`ORBE_SOCK` など）が別のタブ（または Orbe の外）のものなので、ツールを公開しない。
let servesTools =
  CommandLine.arguments.dropFirst().first.map {
    InvokerGate.admitsCaller(agent: $0, as: .mcpServer)
  } ?? true
let servedTools: [[String: Any]] = servesTools ? tools : []
let servedToolNames = Set(servedTools.compactMap { $0["name"] as? String })

// MARK: - control.sock クライアント（1 リクエスト 1 接続・同期）

enum ControlResult {
  case ok(JSONValue)
  case err(String)
}

func controlRequest(method: String, params: JSONValue) -> ControlResult {
  let request = JSONValue.object([
    "jsonrpc": .string("2.0"), "id": .number(1), "method": .string(method), "params": params,
  ])
  let line: Data
  do {
    line = try ControlClient.exchange(Data(request.compactText.utf8), withSocketAt: socketPath)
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

// MARK: - MCP メッセージ処理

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
  let id = message["id"]  // 通知（id 無し）には応答しない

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
    // notifications/initialized 等は通知なので無視。未知の request にはエラーを返す。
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

// stdin を 1 行ずつ読んで処理する。
while let line = readLine(strippingNewline: true) {
  if line.isEmpty { continue }
  guard let data = line.data(using: .utf8),
    let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
  else { continue }
  handle(message, line: data)
}
callsInBackground.wait()
