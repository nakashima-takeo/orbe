import Darwin
import Foundation
import OrbeControlClient
import OrbeJobCore
import OrbePaths

final class CommandContext {
  private let client = ControlClient(socket: OrbePaths.controlSocket())
  let jobWorkspaceId: UUID?

  init() {
    jobWorkspaceId =
      client.isEnclosingInstance
      ? JobEnvironmentName.workspaceId(in: ProcessInfo.processInfo.environment) : nil
  }

  func resolveCurrentTab() -> Int? {
    guard client.isEnclosingInstance else { return nil }
    return ProcessInfo.processInfo.environment["ORBE_TAB"].flatMap(Int.init)
  }

  func exchange(_ request: Data) throws(ControlConnectionError) -> Data {
    try client.exchange(request)
  }
}

let context = CommandContext()

enum RPCResult<Value> {
  case ok(Value)
  case rpcError(code: Int, message: String)
  case transport(String)
}

func controlRequest(method: String, params: [String: Any]) -> RPCResult<Any> {
  var req: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": method, "params": params]
  if context.jobWorkspaceId != nil { req["fromJob"] = true }
  guard let data = try? JSONSerialization.data(withJSONObject: req) else {
    return .transport("request encode failed")
  }
  let line: Data
  do {
    line = try context.exchange(data)
  } catch { return .transport(error.message) }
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

private let topActions: [String: ([String]) -> Never] = [
  "config": runConfig, "ws": runWorkspace, "tab": runTab, "agent": runAgent,
  "session": runSession, "wait": runWait, "harness": runHarness, "job": runJob,
  "calendar": runCalendar,
]
commandGroup(args, nil, topActions, topUsage)
