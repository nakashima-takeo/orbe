import Darwin
import Foundation
import OrbeAgentHook
import OrbeControlClient
import OrbePaths
import OrbeTerminalWire

private let currentTextLimit = 1 << 20
private let reconnectInterval: TimeInterval = 1
private let reconnectLimit = 600

// 対話でない claude では、フックが待つ間に確認が出るかを確かめられない。
func isInteractiveLaunch(env: [String: String]) -> Bool {
  env["CLAUDE_CODE_ENTRYPOINT"] == "cli"
}

func exitWithParent() -> any DispatchSourceProcess {
  let parent = getppid()
  // 起動した claude がすでに終わっていると、親は launchd に替わっている。
  guard parent != 1 else { _exit(0) }
  let watch = DispatchSource.makeProcessSource(
    identifier: parent, eventMask: .exit, queue: .global(qos: .utility))
  watch.setEventHandler { _exit(0) }
  watch.activate()
  // 見張り始める前に終わっていると、終了は知らされない。
  if getppid() != parent { _exit(0) }
  return watch
}

func raisedRequest(from input: [String: Any], env: [String: String]) -> AgentRequestReport.Request?
{
  guard let session = sessionId(from: input), let tool = toolName(from: input) else { return nil }
  let isAttended = env["CLAUDE_CODE_SESSION_ATTENDED"] != "0"
  let isInTmux = env["TMUX"] != nil
  let subagentId = subagentId(from: input)
  // claude は、フックが待つ間、バックグラウンドのサブエージェントの確認を画面に出さない。タブが決まらないと、見られても出せない。
  guard !isSubagentReport(input) || subagentId != nil && isAttended && !isInTmux else {
    return nil
  }
  return AgentRequestReport.Request(
    id: UUID().uuidString, sessionId: session, toolName: tool,
    subject: subject(of: input["tool_input"] as? [String: Any] ?? [:]),
    background: isAttended
      ? nil : AgentRequestReport.Background(cwd: input["cwd"] as? String ?? ""),
    isInTmux: isInTmux, subagentId: subagentId, raisedAt: Date())
}

func subject(of toolInput: [String: Any]) -> String? {
  let argument = ["command", "file_path", "notebook_path", "url"].lazy
    .compactMap { toolInput[$0] as? String }.first
  let question = (toolInput["questions"] as? [[String: Any]])?.first?["question"] as? String
  let planLine = (toolInput["plan"] as? String)?.split(whereSeparator: \.isNewline)
    .first { !$0.allSatisfy(\.isWhitespace) }.map(String.init)
  return (argument ?? question ?? planLine).flatMap(AgentReportText.clipped)
}

func awaitMessage(for requestId: String, input: [String: Any]) -> Data? {
  var params: [String: Any] = ["requestId": requestId, "input": input]
  params["currentText"] = currentText(replacedBy: input)
  let message: [String: Any] = [
    "jsonrpc": "2.0", "id": 1, "method": "await_request_answer", "params": params,
  ]
  // JSONSerialization は、無限大の数を渡すと、捕まえられない例外で異常終了する。
  guard JSONSerialization.isValidJSONObject(message),
    let data = try? JSONSerialization.data(withJSONObject: message),
    data.count < OrbePaths.ControlSocket.lineLimit
  else { return nil }
  return data
}

// Orbe が読むと、macOS がフォルダーへのアクセスの許可を求めることがある。claude は、このファイルをすでに読めている。
private func currentText(replacedBy input: [String: Any]) -> String? {
  guard input["tool_name"] as? String == "Write",
    let path = (input["tool_input"] as? [String: Any])?["file_path"] as? String
  else { return nil }
  var info = stat()
  guard stat(path, &info) == 0 else { return errno == ENOENT ? "" : nil }
  guard info.st_mode & S_IFMT == S_IFREG, info.st_size <= currentTextLimit else { return nil }
  return try? String(contentsOfFile: path, encoding: .utf8)
}

func awaitAnswer(to message: Data, reconnects: Bool) -> String? {
  let client = ControlClient(socket: OrbePaths.controlSocket())
  for attempt in 0..<(reconnects ? reconnectLimit : 1) {
    if attempt > 0 { Thread.sleep(forTimeInterval: reconnectInterval) }
    if let response = try? client.exchange(message) {
      let result = parseHookJSON(response)?["result"] as? [String: Any]
      return result?["output"] as? String
    }
  }
  return nil
}
