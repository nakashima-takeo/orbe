import Darwin
import Foundation
import OrbePaths

let socketPath: String = OrbePaths.controlSocketPath() ?? ""

enum RPCResult<Value> {
  case ok(Value)
  case rpcError(code: Int, message: String)
  case transport(String)
}

func connectControl() -> Int32? {
  let fd = socket(AF_UNIX, SOCK_STREAM, 0)
  guard fd >= 0 else { return nil }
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

func exchange(_ request: Data) throws(TransportFailure) -> Data {
  guard let fd = connectControl() else {
    throw TransportFailure(message: "Orbe not running (cannot connect \(socketPath))")
  }
  defer { close(fd) }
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

var args = Array(CommandLine.arguments.dropFirst())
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
