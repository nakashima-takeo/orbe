import Darwin
import Foundation
import OrbeControlClient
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

func limitWaits(of descriptor: Int32, seconds: Int) {
  var limit = timeval(tv_sec: seconds, tv_usec: 0)
  for option in [SO_SNDTIMEO, SO_RCVTIMEO] {
    _ = setsockopt(
      descriptor, SOL_SOCKET, option, &limit, socklen_t(MemoryLayout<timeval>.size))
  }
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

guard let connection = ControlClient.connect(to: socketPath) else { exit(0) }
defer { close(connection) }
limitWaits(of: connection, seconds: 2)

let req: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "report_agent", "params": params]
guard let data = try? JSONSerialization.data(withJSONObject: req) else { exit(0) }
_ = try? ControlClient.exchange(data, over: connection)
