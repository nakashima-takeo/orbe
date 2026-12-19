import Foundation

/// `Agent` の起動・継続の拒否理由と、子セッションの見出し。
extension HarnessMessages {
  /// 選択肢外の明示モデルの拒否理由に並べるモデル ID の上限。
  static let explicitModelListLimit = 30

  /// 子セッションの見出し（`s2（役割: implementer / グループ: g）`、役割も組も無ければ `s3 `）。後ろに助詞を続ける。
  static func childHeaderLabel(childId: String, role: String?, group: String?) -> String {
    let tags = [
      HarnessTextSanitizer.sanitizeOptionalTitle(role).map { "役割: \($0)" },
      HarnessTextSanitizer.sanitizeOptionalTitle(group).map { "グループ: \($0)" },
    ].compactMap { $0 }
    return tags.isEmpty ? "\(childId) " : "\(childId)（\(tags.joined(separator: " / "))）"
  }

  /// 子の報告・質問の配信要約の先頭（`s2（implementer）`、役割が無ければ `s3 `）。
  static func childSummaryLabel(childId: String, role: String?) -> String {
    HarnessTextSanitizer.sanitizeOptionalTitle(role).map { "\(childId)（\($0)）" } ?? "\(childId) "
  }

  static let agentResumeExclusiveError =
    "Agent ツールの resume は role・cli・model・skill と同時に指定できません。"

  static func agentNestingDepthLimitError(maxDepth: Int) -> String {
    "ネスト深さの上限（\(maxDepth)）に達しているため、子エージェントを起動できません。"
  }

  static func agentRoleRequiredForRestrictedCallerError(callerRole: String) -> String {
    let safeRole = HarnessTextSanitizer.sanitizeTitle(callerRole)
    return "役割「\(safeRole)」のセッションから子エージェントを新規起動するには、起動できる役割から role を指定してください。"
  }

  static func rolelessChildUnderRoleError(callerRole: String) -> String {
    let safeRole = HarnessTextSanitizer.sanitizeTitle(callerRole)
    return "役割「\(safeRole)」のセッションの下にある役割なしの子セッションは継続できません。"
  }

  static func agentExplicitModelInvalidError(
    kind: HarnessAgentKind, requested: String, availableModels: [String]
  ) -> String {
    let safeRequested = HarnessTextSanitizer.sanitizeTitle(requested)
    let listHint = "ListModels(cli: \"\(kind.rawValue)\", refresh: true)"
    var lines = [
      "モデル「\(safeRequested)」は \(kind.rawValue) の選択肢にないため、子エージェントを起動できません。"
        + "明示指定のため別の候補へ切り替えません。"
    ]
    let listed = availableModels.prefix(explicitModelListLimit)
      .map { HarnessTextSanitizer.sanitizeTitle($0) }
    if listed.isEmpty {
      lines.append("\(kind.rawValue) で指定できるモデルは \(listHint) で確認できます。")
    } else {
      let rest = availableModels.count - listed.count
      let more = rest > 0 ? " ほか \(rest) 件（全件は \(listHint) で確認できます）" : ""
      lines.append("\(kind.rawValue) で指定できるモデル: \(listed.joined(separator: ", "))\(more)")
    }
    return lines.joined(separator: "\n")
  }

  static func agentExplicitModelOptionsUnavailableError(
    kind: HarnessAgentKind, requested: String, reason: String?
  ) -> String {
    let safeRequested = HarnessTextSanitizer.sanitizeTitle(requested)
    let message =
      "\(kind.rawValue) のモデル候補を取得できないため、モデル「\(safeRequested)」を確認できず子エージェントを起動できません。"
    guard let safeReason = HarnessTextSanitizer.sanitizeOptionalTitle(reason) else {
      return message
    }
    return "\(message)\n理由: \(safeReason)"
  }

  static func agentExplicitTargetUnavailableError(
    _ evaluation: HarnessCandidateEvaluation, now: Date
  ) -> String {
    let model = HarnessTextSanitizer.sanitizeOptionalTitle(evaluation.model) ?? "既定モデル"
    let reason = fallbackUnavailableReason(evaluation, now: now)
    return "明示指定の \(evaluation.kind.rawValue)/\(model) は使えないため、子エージェントを起動できません（\(reason)）。"
      + "明示指定のため別の候補へ切り替えません。"
  }
}
