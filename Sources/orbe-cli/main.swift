import Darwin
import Foundation
import OrbePaths

// Orbe 自身を構成・操作する CLI（config / ws / tab / agent / session / wait / harness / job / calendar）。
// control.sock（改行区切り JSON-RPC 2.0）へ 1 リクエスト 1 接続で直接送る薄いクライアント。GUI 本体と同じ制御契約面を叩く。socket 解決は
// OrbePaths.controlSocketPath()（ORBE_STATE_DIR 直下・最優先 → ORBE_SOCK → Apple 規定の既定パス）に
// 一本化し、GUI 本体・mcp と同一実装を共有する。
// .app 同梱時は Contents/Resources/bin/orb へ改名され、タブの PATH で bare `orb` に解決する。
// 引数パース・出力・サブコマンドは Support.swift / JobControl.swift / `Commands+<ドメイン>.swift`（手書き）。

// MARK: - socket 解決（OrbePaths に委譲）

let socketPath: String = OrbePaths.controlSocketPath() ?? ""

// MARK: - control.sock クライアント（1 リクエスト 1 接続・同期）

enum RPCResult<Value> {
  case ok(Value)
  case rpcError(code: Int, message: String)
  case transport(String)  // 接続不可・framing 異常等（Orbe 未起動 or タブ外）
}

func connectControl() -> Int32? {
  let fd = socket(AF_UNIX, SOCK_STREAM, 0)
  guard fd >= 0 else { return nil }
  // Orbe が送信の途中で接続を切っても、SIGPIPE で黙って終わらず、書き込みの失敗として返す。プロセス全体で無視すると、出力を途中で
  // 閉じる `| head` で、`FileHandle` が異常終了する。
  var noSigPipe: Int32 = 1
  _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
  var addr = sockaddr_un()
  addr.sun_family = sa_family_t(AF_UNIX)
  let pathBytes = socketPath.utf8CString
  guard pathBytes.count <= 104 else {
    close(fd)
    return nil
  }
  withUnsafeMutablePointer(to: &addr.sun_path) { raw in
    raw.withMemoryRebound(to: CChar.self, capacity: 104) { dst in
      pathBytes.withUnsafeBufferPointer { src in
        dst.update(from: src.baseAddress!, count: src.count)
      }
    }
  }
  let len = socklen_t(MemoryLayout<sockaddr_un>.size)
  let connected = withUnsafePointer(to: &addr) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, len) }
  }
  guard connected == 0 else {
    close(fd)
    return nil
  }
  return fd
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

/// 改行終端の 1 行を読む。1 接続に要求は 1 つなので、改行の後ろに次の応答は無い。改行の前に接続が切れたら nil。
func readResponseLine(_ fd: Int32) -> Data? {
  var line = Data()
  var chunk = [UInt8](repeating: 0, count: 64 * 1024)
  while true {
    let count = read(fd, &chunk, chunk.count)
    guard count > 0 else { return nil }
    if let end = chunk[..<count].firstIndex(of: 0x0A) { return line + chunk[..<end] }
    line += chunk[..<count]
  }
}

struct TransportFailure: Error {
  let message: String
}

/// 要求の 1 行を送り、応答の 1 行を受け取る。
func exchange(_ request: Data) throws(TransportFailure) -> Data {
  guard let fd = connectControl() else {
    throw TransportFailure(message: "Orbe not running (cannot connect \(socketPath))")
  }
  defer { close(fd) }
  // Orbe は、大きさの上限を超える要求と応答で、接続を切る。
  guard writeAll(fd, request + [0x0A]) else {
    throw TransportFailure(
      message: "connection closed while sending the request "
        + "(Orbe may have quit, or the request may be too large)")
  }
  guard let line = readResponseLine(fd) else {
    throw TransportFailure(
      message: "connection closed before the response arrived "
        + "(Orbe may have quit, or the request or the response may be too large)")
  }
  return line
}

func controlRequest(method: String, params: [String: Any]) -> RPCResult<Any> {
  let req: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": method, "params": params]
  guard let data = try? JSONSerialization.data(withJSONObject: req) else {
    return .transport("request encode failed")
  }
  let line: Data
  do { line = try exchange(data) } catch { return .transport(error.message) }
  guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
    return .transport("invalid response")
  }
  if let err = obj["error"] as? [String: Any] {
    return .rpcError(
      code: err["code"] as? Int ?? -32000, message: err["message"] as? String ?? "control error")
  }
  return .ok(obj["result"] ?? [:])
}

// MARK: - ディスパッチ

var args = Array(CommandLine.arguments.dropFirst())
// --json はどこに何度現れてもよい共通フラグ。全て抜き取り、残りを位置引数として扱う
// （1 個だけ抜くと、`orb --json` を包んだラッパ越しの再指定が位置引数に落ちてコマンド名になる）。
while let i = args.firstIndex(of: "--json") {
  wantJSON = true
  args.remove(at: i)
}

if args.isEmpty {
  print(topUsage)
  exit(2)
}

switch args[0] {
case "--help", "-h":
  print(topUsage)
  exit(0)
case "config":
  runConfig(Array(args.dropFirst()))
case "ws":
  runWorkspace(Array(args.dropFirst()))
case "tab":
  runTab(Array(args.dropFirst()))
case "agent":
  runAgent(Array(args.dropFirst()))
case "session":
  runSession(Array(args.dropFirst()))
case "wait":
  runWait(Array(args.dropFirst()))
case "harness":
  runHarness(Array(args.dropFirst()))
case "job":
  runJob(Array(args.dropFirst()))
case "calendar":
  runCalendar(Array(args.dropFirst()))
default:
  usageDie("unknown command: \(args[0])")
}
