import Darwin
import Foundation
import OrbeAgentHook
import OrbeControlClient
import OrbePaths
import OrbeTerminalCore
import OrbeTerminalWire

// claude は、何も書かずに終了コード 0 で終わったフックを、判断なしとみなす。どの失敗でも、この形で終わる。
let env = ProcessInfo.processInfo.environment

guard let tabId = env["ORBE_TAB"].flatMap(Int.init), let socketPath = env["ORBE_SOCK"],
  !socketPath.isEmpty, CommandLine.arguments.count == 2, isInteractiveLaunch(env: env)
else { exit(0) }

let parentWatch = exitWithParent()

guard let input = parseHookJSON(FileHandle.standardInput.readDataToEndOfFile()),
  !isSubagentReport(input), let request = raisedRequest(from: input, env: env),
  let message = awaitMessage(for: request.id, input: input)
else { exit(0) }

let report = AgentRequestReport(
  terminal: TerminalID(tabId), shellId: env[AgentHookReport.shellIdVariable],
  agent: CommandLine.arguments[1], request: request)

let submission = DispatchGroup()
DispatchQueue.global(qos: .userInteractive).async(group: submission) {
  if !ReportSubmission.submit(report.bytes, controlSocket: socketPath) { _exit(0) }
}
_ = submission.wait(timeout: .now() + ReportSubmission.acceptanceLimit)

if let output = awaitAnswer(to: message) {
  try? FileHandle.standardOutput.write(contentsOf: Data(output.utf8))
}
_exit(0)
