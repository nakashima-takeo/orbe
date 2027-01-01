import Darwin
import Foundation
import OrbeAgentHook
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
if isNonInteractive { exit(0) }

let terminal = TerminalID(tabId)
let shellId = env[AgentHookReport.shellIdVariable]
let report: Data
if isSubagentReport(hookObj) {
  guard let subagentId = subagentEndingTools(from: hookObj) else { exit(0) }
  report =
    SubagentToolEndReport(
      terminal: terminal, shellId: shellId, subagentId: subagentId, endedAt: Date()
    ).bytes
} else {
  let reportedState = effectiveState(state, stdin: hookObj)
  let message = agentMessage(state: reportedState, stdin: hookObj)
  report =
    AgentHookReport(
      terminal: terminal, shellId: shellId, agent: agent, state: reportedState,
      sessionId: sessionId(from: hookObj, env: env), message: message?.text,
      messageSource: message?.source, reason: endReason(from: hookObj), reportedAt: Date(),
      completion: completionLeavingBackgroundWork(state: state, stdin: hookObj),
      turnId: turnId(from: hookObj),
      prompt: promptPassage(agent: agent, state: state, stdin: hookObj),
      response: responsePassage(state: state, stdin: hookObj),
      questions: agentQuestions(state: state, stdin: hookObj), toolName: toolName(from: hookObj),
      hasFailed: hasFailedTurn(state: state, stdin: hookObj)
    ).bytes
}

// 送り終えた報告は、このプロセスが先に終わっても、端末ホストに届く。
// メインスレッドが動いている間に exit を呼ぶと、終了処理と競合して異常終了することがある。
DispatchQueue.global(qos: .userInteractive)
  .asyncAfter(deadline: .now() + ReportSubmission.acceptanceLimit) { _exit(0) }
_ = ReportSubmission.submit(report, controlSocket: socketPath)
