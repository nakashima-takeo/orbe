import Foundation

enum HarnessMessages {
  private static let summaryLimit = 120
  private static let deliveryOpenPrefix = "<<<ORBE_DELIVERY"
  private static let deliveryClosePrefix = "<<<END_ORBE_DELIVERY"

  static func toolReference(_ name: String) -> String {
    "`\(HarnessMCPServer.serverName)` の `\(name)`"
  }

  static func humanMessage(_ text: String) -> HarnessDelivery {
    HarnessDelivery(kind: .human, summary: summarize(text), shown: text, text: text)
  }

  static func jobPrompt(_ text: String) -> HarnessDelivery {
    var delivery = humanMessage(text)
    delivery.escapesCommands = true
    return delivery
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
      text: formatSkillBody(skill: skill, args: args, tailHeading: "引数"),
      plugin: skill.plugin
    )
  }

  static func skillName(ofHumanSkill delivery: HarnessDelivery) -> String? {
    guard delivery.kind == .skill, delivery.summary.hasPrefix("/") else { return nil }
    return String(delivery.summary.dropFirst())
  }

  static func skillToolResult(
    skill: HarnessSkillDefinition, args: String?, mcpNames: HarnessMCPConnectionNames
  ) -> String {
    explainingMCPServers(
      of: skill.plugin, connectedAs: mcpNames,
      before: formatSkillBody(skill: skill, args: args, tailHeading: "引数"))
  }

  static func childStartPrompt(
    prompt: String,
    skill: HarnessSkillDefinition?
  ) -> HarnessDelivery {
    let text: String
    if let skill {
      text = formatSkillBody(skill: skill, args: prompt, tailHeading: "依頼内容")
    } else {
      text = prompt
    }
    return HarnessDelivery(
      kind: .fromParent, summary: summarize(prompt), shown: prompt, text: text,
      plugin: skill?.plugin)
  }

  static func childResumePrompt(prompt: String) -> HarnessDelivery {
    HarnessDelivery(kind: .fromParent, summary: summarize(prompt), shown: prompt, text: prompt)
  }

  static func childDone(
    childId: String,
    agent: String?,
    body: String,
    group: String?
  ) -> HarnessDelivery {
    let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
    let resolvedBody = trimmed.isEmpty ? "（最終発言なし）" : trimmed
    let label = childHeaderLabel(childId: childId, agent: agent, group: group)
    let header = "[Orbe] 子セッション \(label)が完了しました。"
    let text = "\(header)\n\n\(resolvedBody)"
    return HarnessDelivery(
      kind: .childDone,
      summary: "\(childSummaryLabel(childId: childId, agent: agent))完了",
      shown: resolvedBody,
      text: text
    )
  }

  static func childFailed(
    childId: String,
    agent: String?,
    reason: String,
    lastMessage: String?,
    group: String?
  ) -> HarnessDelivery {
    let safeReason = HarnessTextSanitizer.sanitizeOutput(reason)
    let label = childHeaderLabel(childId: childId, agent: agent, group: group)
    let header = "[Orbe] 子セッション \(label)が失敗しました。\n理由:\n\(safeReason)"
    let trimmedLast = lastMessage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let text = trimmedLast.isEmpty ? header : "\(header)\n\n最終発言:\n\(trimmedLast)"
    let shown = trimmedLast.isEmpty ? safeReason : "\(safeReason)\n\n\(trimmedLast)"
    return HarnessDelivery(
      kind: .childFailed,
      summary: "\(childSummaryLabel(childId: childId, agent: agent))失敗",
      shown: shown,
      text: text
    )
  }

  static func childQuestion(childId: String, agent: String?, question: String) -> HarnessDelivery {
    let label = childHeaderLabel(childId: childId, agent: agent, group: nil)
    let text =
      "[Orbe] 子セッション \(label)からの質問です。\n"
      + "回答する場合は \(toolReference("Agent")) に `resume`（\"\(childId)\"）と `prompt` を指定してください。\n\n"
      + question
    return HarnessDelivery(
      kind: .childQuestion,
      summary: "\(childSummaryLabel(childId: childId, agent: agent))からの質問",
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
      let rawLabel = question.header.isEmpty ? question.question : question.header
      let label = HarnessTextSanitizer.sanitizeTitle(rawLabel)
      lines.append("- \(label): \(answer)")
    }
    let body = lines.joined(separator: "\n")
    let text = "[Orbe] 質問 \(questionId) に対する利用者からの回答です。\n\(body)"
    return HarnessDelivery(
      kind: .userAnswer,
      summary: userAnswerSummary(questionId: questionId),
      shown: body,
      text: text
    )
  }

  static func formatTurnPrompt(
    _ deliveries: [HarnessDelivery],
    cliCommands: [HarnessCLICommand],
    mcpNames: HarnessMCPConnectionNames,
    boundaryGenerator: () -> String = defaultBoundary
  ) -> String {
    if deliveries.count == 1, isUnframedSingleDelivery(deliveries[0]) {
      return deliveries[0].promptText(using: cliCommands, mcpNames: mcpNames)
    }
    let items = deliveries.map {
      (kind: $0.kind, text: $0.promptText(using: cliCommands, mcpNames: mcpNames))
    }
    var boundary = boundaryGenerator()
    while items.contains(where: { $0.text.range(of: boundary, options: .literal) != nil }) {
      boundary = boundaryGenerator()
    }
    return items.map { item in
      "\(deliveryOpenPrefix) kind=\"\(item.kind.rawValue)\" boundary=\"\(boundary)\">>>\n"
        + "\(item.text)\n"
        + "\(deliveryClosePrefix) boundary=\"\(boundary)\">>>"
    }.joined(separator: "\n\n")
  }

  static func defaultBoundary() -> String {
    var rng = SystemRandomNumberGenerator()
    return hex64(rng.next()) + hex64(rng.next())
  }

  private static func isUnframedSingleDelivery(_ delivery: HarnessDelivery) -> Bool {
    let startsWithCommand = delivery.text.drop(while: \.isWhitespace).hasPrefix("/")
    return switch delivery.kind {
    case .human, .skill, .fromParent:
      delivery.text.range(of: deliveryOpenPrefix, options: .literal) == nil
        && delivery.text.range(of: deliveryClosePrefix, options: .literal) == nil
        && !(delivery.escapesCommands && startsWithCommand)
    case .childDone, .childFailed, .childQuestion, .userAnswer, .notice:
      false
    }
  }

  private static func hex64(_ value: UInt64) -> String {
    let raw = String(value, radix: 16, uppercase: false)
    if raw.count >= 16 { return raw }
    return String(repeating: "0", count: 16 - raw.count) + raw
  }

  static func askParentAcceptedResult() -> String {
    "親セッションへの質問を受け付けました。回答は次のメッセージで届きます。"
  }

  static func askUserAcceptedResult(questionId: String) -> String {
    "利用者への質問（\(questionId)）を受け付けました。回答は次のメッセージで届きます。"
  }

  static let rootAskParentError =
    "親セッションは \(toolReference("AskParent")) を使用できません。"
    + "利用者へ質問する場合は \(toolReference("AskUserQuestion")) を使用してください。"

  static let interruptedToolError = "ターンが中断されたため、ツール呼び出しを受け付けられません。"

  static let listModelsUnavailableError = "この会話ではモデル一覧を取得できません。"

  static let modelProbeUnavailable = "CLI が見つからないため、モデル候補を取得できません。"
  static let modelProbeUnsupported = "この CLI はモデル候補の取得に対応していません。"
  static let modelProbeLaunchFailed = "CLI を起動できないため、モデル候補を取得できません。"
  static let modelProbeTimedOut = "モデル候補の取得が時間内に完了しませんでした。"
  static let modelProbeInvalidResponse = "モデル候補の応答を解釈できませんでした。"
  static let modelProbeExited = "モデル候補の取得中に CLI が終了しました。"
  static let modelProbeTerminating = "終了処理中のため、モデル候補を取得できません。"
  static let modelProbeAdapterMutating = "アダプタの更新処理中のため、モデル候補を取得できません。"
  static let modelProbeCancelled = "モデル候補の取得を取り消しました。"
  static let modelProbeSaveFailed = "取得したモデル候補を保存できませんでした。"

  static let agyQuotaExceededError = "agy の利用枠が上限に達したため、ターンを完了できませんでした。"

  static func fallbackExhaustedChildError(
    evaluations: [HarnessCandidateEvaluation], explicitOnly: Bool,
    probeFailure: (target: HarnessAgentPreferredTarget, reason: String?)?, now: Date
  ) -> String {
    let recovery = evaluations.earliestRecoveryAt
      .flatMap { HarnessUsagePresentation.formatResetRemaining(resetsAt: $0, now: now) }
    let cause = explicitOnly ? "指定の起動先が利用できない" : "フォールバック優先順に利用可能な候補がない"
    let summary =
      "\(cause)ため、子エージェントを起動できません" + (recovery.map { "（最短回復 \($0)）。" } ?? "。")
    var candidates = evaluations.map {
      "\(launchTargetLabel($0.kind, $0.model)) — \(fallbackUnavailableReason($0, now: now))"
    }
    if let (target, reason) = probeFailure {
      let detail = HarnessTextSanitizer.sanitizeOptionalTitle(reason).map { "（\($0)）" } ?? ""
      candidates.insert(
        "\(launchTargetLabel(target.kind, target.model)) — モデル候補を取得できません\(detail)", at: 0)
    }
    if !explicitOnly {
      candidates = candidates.enumerated().map { "\($0.offset + 1). \($0.element)" }
    }
    return ([summary] + candidates).joined(separator: "\n")
  }

  static func fallbackUnavailableReason(
    _ evaluation: HarnessCandidateEvaluation, now: Date
  ) -> String {
    switch evaluation.unavailability {
    case .adapterUnavailable(let error):
      return error.isMissingAdapter ? "ACP アダプタ未導入" : "ACP アダプタの設定エラー"
    case .reserved:
      return "温存中"
    case .quotaReached(_, let isHardLimit, let limitingSlot, let recoveryAt, _):
      let window = limitingSlot.map(HarnessUsagePresentation.windowLabel) ?? "従量課金枠"
      let state = isHardLimit ? "上限" : "しきい値到達"
      let remaining = HarnessUsagePresentation.formatResetRemaining(resetsAt: recoveryAt, now: now)
      return "\(window) \(state)" + (remaining.map { "（\($0)）" } ?? "")
    case nil:
      return "利用可能"
    }
  }

  static func initialConnectFailedChildError(childId: String) -> String {
    "子セッション \(childId) は初回接続に失敗しており継続できません。resume を外して新規起動してください。"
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

  static func extractLeadingSessionId(from summary: String) -> String? {
    guard summary.first == "s" else { return nil }
    let digits = summary.dropFirst().prefix { $0.isASCII && $0.isNumber }
    guard !digits.isEmpty else { return nil }
    let remainder = summary.dropFirst(1 + digits.count)
    if let next = remainder.first, next.isASCII, next.isLetter || next.isNumber || next == "_" {
      return nil
    }
    return "s\(digits)"
  }

  static func conversationTitle(from shown: String) -> String {
    HarnessTextSanitizer.sanitizeTitle(shown)
  }

  private static func formatSkillBody(
    skill: HarnessSkillDefinition,
    args: String?,
    tailHeading: String
  ) -> String {
    let header = [
      "スキル: \(skill.name)",
      "スキルのディレクトリ: \(skill.directory)",
      "本文中の相対パス（references/ や scripts/ など）は、このディレクトリを起点に解決してください。",
    ].joined(separator: "\n")
    let trimmedBody = HarnessInstructionText.normalizeForPrompt(skill.body)
    let notes = pluginNotes(
      for: trimmedBody, plugin: skill.plugin, skillDirectory: skill.directory)
    var blocks = [([header] + notes).joined(separator: "\n")]
    if !trimmedBody.isEmpty {
      blocks.append(trimmedBody)
    }
    if let args {
      let trimmedArgs = HarnessInstructionText.trimUnicodeWhitespace(args)
      if !trimmedArgs.isEmpty {
        blocks.append("## \(tailHeading)\n\n\(trimmedArgs)")
      }
    }
    return blocks.joined(separator: "\n\n")
  }

  private static func summarize(_ raw: String) -> String {
    HarnessTextSanitizer.sanitizeTitle(raw, limit: summaryLimit)
  }
}

extension HarnessMessages {
  private static func userAnswerSummary(questionId: String) -> String {
    "質問 \(questionId) の回答"
  }

  static func isAnswer(
    _ kind: HarnessDeliveryKind, summary: String, to wait: HarnessWait
  ) -> Bool {
    switch (wait, kind) {
    case (.child(let id), .childDone), (.child(let id), .childFailed):
      extractLeadingSessionId(from: summary) == id
    case (.user(let questionId), .userAnswer):
      summary == userAnswerSummary(questionId: questionId)
    default:
      false
    }
  }

  static func notice(
    cause: HarnessCancelCause, inputs: HarnessInterruptedInputs
  ) -> HarnessDelivery {
    switch cause {
    case .interrupt:
      notice(
        summary: "中断通知", body: "[Orbe] 利用者の中断により、その時点で未完了だった処理と待機は終了しました。",
        inputs: inputs)
    case .exit:
      notice(
        summary: "終了に伴う中断通知", body: "[Orbe] 前回の終了に伴い、未完了の処理と待機は中断されました。",
        inputs: inputs)
    case .modelSwitchFailed:
      notice(summary: "切り替え失敗通知", body: modelSwitchFailedNotice, inputs: inputs)
    }
  }

  static func exhaustionNotice(inputs: HarnessInterruptedInputs) -> HarnessDelivery? {
    guard !inputs.steered.isEmpty else { return nil }
    return notice(
      summary: "停止通知", body: "[Orbe] \(fallbackExhaustedStopReason)", inputs: inputs)
  }

  private static let modelSwitchFailedNotice =
    "[Orbe] モデルの切り替えに失敗したため、作業は途中で止まりました。以下の依頼の残りを続けてください。"

  private static func notice(
    summary: String, body: String, inputs: HarnessInterruptedInputs
  ) -> HarnessDelivery {
    var paragraphs = [body]
    if !inputs.unfinishedRequest.isEmpty {
      if body != modelSwitchFailedNotice { paragraphs.append(modelSwitchFailedNotice) }
      paragraphs.append(
        HarnessHandoffContext.inputText(inputs.unfinishedRequest + inputs.steered))
    } else if !inputs.steered.isEmpty {
      paragraphs += [
        "次の発言は、中断されたターンの途中で届いたもので、読まれていない可能性があります。",
        HarnessHandoffContext.inputText(inputs.steered),
      ]
    }
    return HarnessDelivery(
      kind: .notice, summary: summary, shown: body,
      text: paragraphs.joined(separator: "\n\n"))
  }
}
