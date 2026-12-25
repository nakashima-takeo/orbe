import Darwin
import Foundation
import OrbeProcess

let env = ProcessInfo.processInfo.environment

guard let tabIdStr = env["ORBE_TAB"], let tabId = Int(tabIdStr),
  let socketPath = env["ORBE_SOCK"], !socketPath.isEmpty
else { exit(0) }

let args = CommandLine.arguments
guard args.count >= 3 else { exit(0) }
let agent = args[1]
let state = args[2]
guard !agent.isEmpty, !state.isEmpty else { exit(0) }
guard InvokerGate.admitsCaller(agent: agent, as: .hook) else { exit(0) }

let hookObj = parseHookJSON(FileHandle.standardInput.readDataToEndOfFile())

if isSubagentReport(hookObj) { exit(0) }

func connectControl() -> Int32? {
  let fd = socket(AF_UNIX, SOCK_STREAM, 0)
  guard fd >= 0 else { return nil }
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
  var timeout = timeval(tv_sec: 2, tv_usec: 0)
  let timeoutLength = socklen_t(MemoryLayout<timeval>.size)
  _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, timeoutLength)
  _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, timeoutLength)
  var noSigPipe: Int32 = 1
  _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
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

func awaitResponseLine(_ fd: Int32) {
  var byte: UInt8 = 0
  while read(fd, &byte, 1) > 0, byte != 0x0A {}
}

let resumeId =
  sessionId(from: hookObj)
  ?? env["ANTIGRAVITY_CONVERSATION_ID"].flatMap { $0.isEmpty ? nil : $0 }
let reportedState = effectiveState(state, stdin: hookObj)
var params: [String: Any] = [
  "tabId": tabId, "agent": agent, "state": reportedState,
]
if let resumeId { params["sessionId"] = resumeId }
if let message = agentMessage(state: reportedState, stdin: hookObj) {
  params["message"] = message.text
  params["messageSource"] = message.source
}
if let reason = endReason(from: hookObj) { params["reason"] = reason }

guard let fd = connectControl() else { exit(0) }
defer { close(fd) }

let req: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "report_agent", "params": params]
guard var data = try? JSONSerialization.data(withJSONObject: req) else { exit(0) }
data.append(0x0A)
if writeAll(fd, data) { awaitResponseLine(fd) }
