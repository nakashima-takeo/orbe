import Darwin
import Foundation
import OrbePaths
import OrbeProcess
import OrbeTerminalCore
import OrbeTerminalWire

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

let isNonInteractive = isNonInteractiveLaunch(agent: agent, env: env) {
  InvokerGate.codexProcess(of: .hook).flatMap(ProcessArguments.init)?.arguments
}
if isSubagentReport(hookObj) || isNonInteractive { exit(0) }

let reportedState = effectiveState(state, stdin: hookObj)
let message = agentMessage(state: reportedState, stdin: hookObj)
let report = AgentHookReport(
  terminal: TerminalID(tabId), shellId: env[AgentHookReport.shellIdVariable], agent: agent,
  state: reportedState, sessionId: sessionId(from: hookObj, env: env), message: message?.text,
  messageSource: message?.source, reason: endReason(from: hookObj), reportedAt: Date(),
  completion: completionLeavingBackgroundWork(state: state, stdin: hookObj),
  turnId: turnId(from: hookObj), prompt: promptPassage(agent: agent, state: state, stdin: hookObj),
  response: responsePassage(state: state, stdin: hookObj),
  questions: agentQuestions(state: state, stdin: hookObj))

// 送り終えた報告は、このプロセスが先に終わっても、端末ホストに届く。
// メインスレッドが動いている間に exit を呼ぶと、終了処理と競合して異常終了することがある。
DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 0.5) { _exit(0) }

let reportSocket = TerminalHostPaths(controlSocket: socketPath).reportSocket
guard let descriptor = try? UnixSocket.connect(to: reportSocket) else { exit(0) }
let connection = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
guard (try? connection.write(contentsOf: report.bytes)) != nil, shutdown(descriptor, SHUT_WR) == 0
else { exit(0) }
_ = try? connection.read(upToCount: 1)
