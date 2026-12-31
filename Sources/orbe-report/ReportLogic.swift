import Foundation
import OrbeSessionLog
import OrbeTerminalWire

func parseHookJSON(_ data: Data) -> [String: Any]? {
  guard !data.isEmpty else { return nil }
  return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
}

func sessionId(from obj: [String: Any]?, env: [String: String] = [:]) -> String? {
  let candidate =
    [
      obj?["session_id"] as? String, obj?["conversationId"] as? String,
      env["ANTIGRAVITY_CONVERSATION_ID"],
    ]
    .compactMap { $0 }
    .first { !$0.isEmpty }
  guard let candidate, AgentSessionId.isSafe(candidate) else { return nil }
  return candidate
}

func turnId(from obj: [String: Any]?) -> String? {
  let candidate = [obj?["prompt_id"] as? String, obj?["turn_id"] as? String]
    .compactMap { $0 }
    .first { !$0.isEmpty }
  guard let candidate, AgentSessionId.isSafe(candidate) else { return nil }
  return candidate
}

func isSubagentReport(_ obj: [String: Any]?) -> Bool {
  guard let obj else { return false }
  if let id = obj["agent_id"] as? String, !id.isEmpty { return true }
  if let cid = obj["conversationId"] as? String, !cid.isEmpty,
    let rcid = obj["rootConversationId"] as? String, !rcid.isEmpty,
    cid != rcid
  {
    return true
  }
  return false
}

func isNonInteractiveLaunch(
  agent: String, env: [String: String], codexArguments: () -> [String]?
) -> Bool {
  switch agent {
  case "claude":
    // 対話の claude は非対話の親から種別を受け継ぎ、背景の会話は対話でも ATTENDED が 0 なので、片方では決まらない。
    return env["CLAUDE_CODE_ENTRYPOINT"] == "sdk-cli"
      && env["CLAUDE_CODE_SESSION_ATTENDED"] == "0"
  case "codex":
    return codexArguments().flatMap(firstCodexWord).map(["exec", "e", "review"].contains) ?? false
  default:
    return false
  }
}

private func firstCodexWord(in arguments: [String]) -> String? {
  var rest = arguments.dropFirst()
  while let word = rest.popFirst(), word != "--" {
    guard isCodexOption(word) else { return word }
    if codexSingleValueOptions.contains(word) {
      rest = rest.dropFirst()
    } else if codexMultiValueOptions.contains(word) {
      rest = rest.drop { !isCodexOption($0) }
    }
  }
  return nil
}

private func isCodexOption(_ word: String) -> Bool {
  word.hasPrefix("-") && word != "-"
}

// codex 0.180.0 の、値を 1 つ取るオプションと、次のオプションの直前までの語をすべて値に取るオプション。
private let codexSingleValueOptions: Set = [
  "-c", "--config", "--enable", "--disable", "--remote", "--remote-auth-token-env", "--env",
  "-m", "--model", "--local-provider", "-p", "--profile", "-s", "--sandbox", "-C", "--cd",
  "--add-dir", "-a", "--ask-for-approval",
]
private let codexMultiValueOptions: Set = ["-i", "--image"]

func effectiveState(_ state: String, stdin obj: [String: Any]?) -> String {
  state == "done" && leavesBackgroundWork(obj) ? "working" : state
}

func completionLeavingBackgroundWork(
  state: String, stdin obj: [String: Any]?
) -> AgentHookReport.Completion? {
  guard state == "done", leavesBackgroundWork(obj) else { return nil }
  return AgentHookReport.Completion(message: agentMessage(state: state, stdin: obj)?.text)
}

private func leavesBackgroundWork(_ obj: [String: Any]?) -> Bool {
  let running =
    (obj?["background_tasks"] as? [[String: Any]])?
    .contains(where: { ($0["status"] as? String) == "running" }) ?? false
  let notFullyIdle = (obj?["fullyIdle"] as? Bool) == false
  return running || notFullyIdle
}

func agentMessage(state: String, stdin obj: [String: Any]?) -> (text: String, source: String)? {
  guard let obj else { return nil }
  switch state {
  case "waiting":
    if let message = truncateMessage(obj["message"] as? String) {
      return (message, "notification")
    }
    let input =
      obj["tool_input"] as? [String: Any]
      ?? (obj["toolCall"] as? [String: Any])?["args"] as? [String: Any]
    guard let questions = input?["questions"] as? [[String: Any]],
      let question = truncateMessage(questions.first?["question"] as? String)
    else { return nil }
    return (question, "tool")
  case "done":
    return truncateMessage(obj["last_assistant_message"] as? String).map { ($0, "tool") }
  default:
    return nil
  }
}

func promptPassage(agent: String, state: String, stdin obj: [String: Any]?) -> Passage? {
  guard state == "working",
    let prompt = obj?["prompt"] as? String ?? obj?["lastUserInput"] as? String
  else { return nil }
  return (agent == "claude" ? userText(inClaudePrompt: prompt) : prompt).flatMap { Passage($0) }
}

// claude は、貼り付けた文を、同じ id の 2 行で囲んで渡す。
// swiftlint:disable:next force_try
private let claudePaste = try! NSRegularExpression(
  pattern: #"^<pasted_content id="(\w+)">\n(.*?)\n</pasted_content id="\1">$"#,
  options: [.anchorsMatchLines, .dotMatchesLineSeparators, .useUnixLineSeparators])

// claude は、バックグラウンドの作業の完了、サブエージェントからの報告や連絡、利用上限で止まった作業の自動の再開も、利用者の指示と同じ hook で知らせる。
private let claudeNotices = [
  "<task-notification>", "<agent-message ", "Your claude.ai usage limit has reset.",
  "Your claude.ai usage is available again before the usage-limit reset.",
]

private func userText(inClaudePrompt prompt: String) -> String? {
  guard !claudeNotices.contains(where: prompt.hasPrefix) else { return nil }
  return claudePaste.stringByReplacingMatches(
    in: prompt, range: NSRange(location: 0, length: prompt.utf16.count), withTemplate: "$2")
}

func responsePassage(state: String, stdin obj: [String: Any]?) -> Passage? {
  // StopFailure の last_assistant_message は、API のエラーの文。
  guard state == "done", obj?["hook_event_name"] as? String != "StopFailure" else { return nil }
  return (obj?["last_assistant_message"] as? String).flatMap { Passage($0) }
}

func agentQuestions(state: String, stdin obj: [String: Any]?) -> [AgentHookReport.Question]? {
  guard state == "waiting",
    let args = (obj?["toolCall"] as? [String: Any])?["args"] as? [String: Any],
    let questions = args["questions"] as? [[String: Any]]
  else { return nil }
  return AgentHookReport.Question.sanitized(
    questions.map {
      AgentHookReport.Question(
        question: $0["question"] as? String ?? "", options: $0["options"] as? [String] ?? [],
        multiSelect: $0["is_multi_select"] as? Bool ?? false)
    })
}

func endReason(from obj: [String: Any]?) -> String? {
  truncateMessage(obj?["reason"] as? String)
}

func truncateMessage(_ s: String?) -> String? {
  s.flatMap(AgentReportText.sanitized)
}
