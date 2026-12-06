import Foundation

/// セッション間配信メッセージと 4 ツールの受付・案内文面を生成する。
enum HarnessMessages {
  private static let summaryLimit = 120

  static func humanMessage(_ text: String) -> HarnessDelivery {
    HarnessDelivery(kind: .human, summary: summarize(text), shown: text, text: text)
  }

  static func humanSkill(
    shown: String,
    skill: HarnessSkillDefinition,
    args: String?
  ) -> HarnessDelivery {
    HarnessDelivery(
      kind: .skill,
      summary: "/\(skill.name)",
      shown: shown,
      text: formatSkillBody(skill: skill, args: args)
    )
  }

  static func skillToolResult(skill: HarnessSkillDefinition, args: String?) -> String {
    formatSkillBody(skill: skill, args: args)
  }

  static func childStartPrompt(
    prompt: String,
    skill: HarnessSkillDefinition?
  ) -> HarnessDelivery {
    let text: String
    if let skill {
      text = "\(formatSkillBody(skill: skill, args: nil))\n\n\(prompt)"
    } else {
      text = prompt
    }
    return HarnessDelivery(kind: .fromParent, summary: summarize(prompt), shown: prompt, text: text)
  }

  static func childResumePrompt(prompt: String) -> HarnessDelivery {
    HarnessDelivery(kind: .fromParent, summary: summarize(prompt), shown: prompt, text: prompt)
  }

  static func childDone(
    childId: String,
    role: String,
    body: String,
    group: String?
  ) -> HarnessDelivery {
    let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
    let resolvedBody = trimmed.isEmpty ? "（最終発言なし）" : trimmed
    let groupTag = group.map { " / グループ: \($0)" } ?? ""
    let header = "[Orbe] 子セッション \(childId)（役割: \(role)\(groupTag)）が完了しました。"
    let text = "\(header)\n\n\(resolvedBody)"
    return HarnessDelivery(
      kind: .childDone,
      summary: "\(childId)（\(role)）完了",
      shown: resolvedBody,
      text: text
    )
  }

  static func childFailed(
    childId: String,
    role: String,
    reason: String,
    lastMessage: String?,
    group: String?
  ) -> HarnessDelivery {
    let groupTag = group.map { " / グループ: \($0)" } ?? ""
    let header = "[Orbe] 子セッション \(childId)（役割: \(role)\(groupTag)）が失敗しました。\n理由: \(reason)"
    let trimmedLast = lastMessage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let text = trimmedLast.isEmpty ? header : "\(header)\n\n最終発言:\n\(trimmedLast)"
    let shown = trimmedLast.isEmpty ? reason : "\(reason)\n\n\(trimmedLast)"
    return HarnessDelivery(
      kind: .childFailed,
      summary: "\(childId)（\(role)）失敗",
      shown: shown,
      text: text
    )
  }

  static func childQuestion(childId: String, role: String, question: String) -> HarnessDelivery {
    let text =
      "[Orbe] 子セッション \(childId)（役割: \(role)）からの質問です。\n"
      + "回答する場合は Agent(resume: \"\(childId)\", prompt: ...) を使用してください。\n\n"
      + question
    return HarnessDelivery(
      kind: .childQuestion,
      summary: "\(childId)（\(role)）からの質問",
      shown: question,
      text: text
    )
  }

  static func userAnswer(
    questionId: String,
    questions: [HarnessUserQuestion],
    answers: [String]
  ) -> HarnessDelivery {
    var lines: [String] = []
    for (index, question) in questions.enumerated() {
      let answer = index < answers.count ? answers[index] : ""
      let label = question.header.isEmpty ? question.question : question.header
      lines.append("- \(label): \(answer)")
    }
    let body = lines.joined(separator: "\n")
    let text = "[Orbe] 質問 \(questionId) に対する利用者からの回答です。\n\(body)"
    return HarnessDelivery(
      kind: .userAnswer,
      summary: "質問 \(questionId) の回答",
      shown: body,
      text: text
    )
  }

  static func notice(cause: HarnessCancelCause) -> HarnessDelivery {
    let body: String
    let summary: String
    switch cause {
    case .interrupt:
      summary = "中断通知"
      body = "[Orbe] 直前の処理は利用者により中断されました。"
    case .exit:
      summary = "終了に伴う中断通知"
      body = "[Orbe] 前回の終了に伴い、未完了の処理と待機は中断されました。"
    }
    return HarnessDelivery(kind: .notice, summary: summary, shown: body, text: body)
  }

  static func agentStartedResult(childId: String, role: String, group: String?) -> String {
    let groupNote = group.map { "グループ「\($0)」の全員が完了した時点でまとめて届きます。" } ?? "完了または質問は次のメッセージで届きます。"
    return "子セッション \(childId)（役割: \(role)）の起動を受け付けました。\(groupNote)"
  }

  static func agentResumedResult(childId: String, group: String?) -> String {
    let groupNote = group.map { "グループ「\($0)」の全員が完了した時点でまとめて届きます。" } ?? "完了または質問は次のメッセージで届きます。"
    return "子セッション \(childId) への続行メッセージを受け付けました。\(groupNote)"
  }

  static func askParentAcceptedResult() -> String {
    "親セッションへの質問を受け付けました。回答は次のメッセージで届きます。"
  }

  static func askUserAcceptedResult(questionId: String) -> String {
    "利用者への質問（\(questionId)）を受け付けました。回答は次のメッセージで届きます。"
  }

  static let rootAskParentError =
    "親セッションは AskParent を使用できません。利用者へ質問する場合は AskUserQuestion を使用してください。"

  static let interruptedToolError = "ターンが中断されたため、ツール呼び出しを受け付けられません。"

  static let agentExclusiveRoleResumeError =
    "Agent ツールでは role と resume のいずれか一方のみを指定してください。"

  static let agentSkillRequiresRoleError =
    "Agent ツールの skill は role 指定時のみ併用できます。"

  static func initialConnectFailedChildError(childId: String) -> String {
    "子セッション \(childId) は初回接続に失敗しており継続できません。role を指定して新規起動してください。"
  }

  static func childNotFoundError(childId: String) -> String {
    "直接の子セッションが見つかりません: \(childId)"
  }

  static func childStillWaitingGroupError(childId: String) -> String {
    "子セッション \(childId) は未報告のためグループを指定できません。"
  }

  static func groupClosedError(name: String, pending: [String]) -> String {
    let list = pending.joined(separator: ", ")
    return "グループ「\(name)」は確定済みです（未報告: \(list)）。全員の報告完了後に再利用してください。"
  }

  static func conversationTitle(from shown: String) -> String {
    HarnessTextSanitizer.sanitizeTitle(shown)
  }

  private static func formatSkillBody(skill: HarnessSkillDefinition, args: String?) -> String {
    var parts = [
      "スキル: \(skill.name)",
      "スキルのディレクトリ: \(skill.directory)",
    ]
    if let args {
      let trimmed = args.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty { parts.append("引数: \(trimmed)") }
    }
    if !skill.body.isEmpty { parts.append(skill.body) }
    return parts.joined(separator: "\n")
  }

  private static func summarize(_ raw: String) -> String {
    HarnessTextSanitizer.sanitizeTitle(raw, limit: summaryLimit)
  }
}
