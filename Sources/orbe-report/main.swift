import Darwin
import Foundation
import OrbeControlClient
import OrbeProcess

// Orbe エージェント状態の報告 CLI。各 CLI の hook（シム orbe-agent-status.sh）から
// `orbe-report <agent> <state>` で呼ばれ、発信元タブの状態を Orbe の制御ソケットへ
// JSON-RPC 1 行で送る。Orbe が注入する env（ORBE_TAB/ORBE_SOCK）が無ければ no-op。
// 応答の 1 行まで待つのは、hook が終わる前に報告を Orbe へ反映させ終えるため。hook は claude のターンを
// 同期で止めるので、送受信の待ちには 2 秒の上限を付け、Orbe が応答しなくても exit 0 で抜ける。

let env = ProcessInfo.processInfo.environment

// Orbe 内タブの目印が無ければ Orbe 外＝no-op。
guard let tabIdStr = env["ORBE_TAB"], let tabId = Int(tabIdStr),
  let socketPath = env["ORBE_SOCK"], !socketPath.isEmpty
else { exit(0) }

let args = CommandLine.arguments
guard args.count >= 3 else { exit(0) }
let agent = args[1]
let state = args[2]
guard !agent.isEmpty, !state.isEmpty else { exit(0) }
// デーモン経由の codex の hook は、受け継いだ環境変数（`ORBE_TAB` など）が別のタブ（または Orbe の外）のものなので報告しない。
guard InvokerGate.admitsCaller(agent: agent, as: .hook) else { exit(0) }

// hook の stdin JSON は一度しか読めないため、1 回だけパースして ReportLogic.swift の各判定・抽出に共用する。
let hookObj = parseHookJSON(FileHandle.standardInput.readDataToEndOfFile())

// サブエージェントの hook はタブの状態ではないため、ソケット接続前に落とす。
if isSubagentReport(hookObj) { exit(0) }

func limitWaits(of descriptor: Int32, seconds: Int) {
  var limit = timeval(tv_sec: seconds, tv_usec: 0)
  for option in [SO_SNDTIMEO, SO_RCVTIMEO] {
    _ = setsockopt(
      descriptor, SOL_SOCKET, option, &limit, socklen_t(MemoryLayout<timeval>.size))
  }
}

// resume 用 ID: stdin JSON に無ければ env ANTIGRAVITY_CONVERSATION_ID（非空のみ）。
let resumeId =
  sessionId(from: hookObj)
  ?? env["ANTIGRAVITY_CONVERSATION_ID"].flatMap { $0.isEmpty ? nil : $0 }
let reportedState = effectiveState(state, stdin: hookObj)
var params: [String: Any] = [
  "tabId": tabId, "agent": agent, "state": reportedState,
]
if let resumeId { params["sessionId"] = resumeId }
// waiting/done の文言（Notification message・質問文・最終応答）と、その出所。無ければ載せない。
if let message = agentMessage(state: reportedState, stdin: hookObj) {
  params["message"] = message.text
  params["messageSource"] = message.source
}
// SessionEnd の終了理由。payload に `reason` を持つ hook はこれだけなので state で門番しない。
if let reason = endReason(from: hookObj) { params["reason"] = reason }

// Orbe が動いていなければ接続できない＝no-op（exit 0）。
guard let connection = ControlClient.connect(to: socketPath) else { exit(0) }
defer { close(connection) }
limitWaits(of: connection, seconds: 2)

let req: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "report_agent", "params": params]
guard let data = try? JSONSerialization.data(withJSONObject: req) else { exit(0) }
_ = try? ControlClient.exchange(data, over: connection)
