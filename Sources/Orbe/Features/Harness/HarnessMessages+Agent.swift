import Foundation

extension HarnessMessages {
  static let explicitModelListLimit = 30

  static func childHeaderLabel(childId: String, role: String?, group: String?) -> String {
    let tags = [
      HarnessTextSanitizer.sanitizeOptionalTitle(role).map { "役割: \($0)" },
      HarnessTextSanitizer.sanitizeOptionalTitle(group).map { "グループ: \($0)" },
    ].compactMap { $0 }
    return tags.isEmpty ? "\(childId) " : "\(childId)（\(tags.joined(separator: " / "))）"
  }

  static func childSummaryLabel(childId: String, role: String?) -> String {
    HarnessTextSanitizer.sanitizeOptionalTitle(role).map { "\(childId)（\($0)）" } ?? "\(childId) "
  }

  static func launchTargetLabel(_ kind: HarnessAgentKind, _ model: String?) -> String {
    HarnessTextSanitizer.sanitizeOptionalTitle(model).map { "\(kind.rawValue)/\($0)" }
      ?? "\(kind.rawValue)（既定モデル）"
  }

  static func agentStartedResult(
    childId: String, role: String?, group: String?, target: HarnessAgentLaunchTarget
  ) -> String {
    let groupNote = group.map { "グループ「\($0)」の全員が完了した時点でまとめて届きます。" } ?? "完了または質問は次のメッセージで届きます。"
    let label = childHeaderLabel(childId: childId, role: role, group: nil)
    let fallbackNote =
      target.fallbackFrom.map {
        "指定の \(launchTargetLabel($0.kind, $0.model)) は利用不可のためフォールバックしました。"
      } ?? ""
    return "子セッション \(label)の起動を受け付けました。"
      + "起動先は \(launchTargetLabel(target.kind, target.model)) です。\(fallbackNote)\(groupNote)"
  }

  static func agentResumedResult(childId: String, group: String?) -> String {
    let groupNote = group.map { "グループ「\($0)」の全員が完了した時点でまとめて届きます。" } ?? "完了または質問は次のメッセージで届きます。"
    return "子セッション \(childId) への続行メッセージを受け付けました。\(groupNote)"
  }

  static let agentResumeExclusiveError =
    "\(toolReference("Agent")) の resume は role・cli・model・skill と同時に指定できません。"

  static func agentNestingDepthLimitError(maxDepth: Int) -> String {
    "ネスト深さの上限（\(maxDepth)）に達しているため、子エージェントを起動できません。"
  }

  static func agentExplicitModelInvalidError(
    kind: HarnessAgentKind, requested: String, availableModels: [String]
  ) -> String {
    let safeRequested = HarnessTextSanitizer.sanitizeTitle(requested)
    let listHint = toolReference("ListModels(cli: \"\(kind.rawValue)\", refresh: true)")
    var lines = [
      "モデル「\(safeRequested)」は \(kind.rawValue) の選択肢にないため、子エージェントを起動できません。"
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

  static func effortUnavailable(_ unavailable: HarnessUnavailableEffort) -> String {
    let effort = HarnessTextSanitizer.sanitizeTitle(unavailable.effort)
    let target = launchTargetLabel(unavailable.kind, unavailable.model)
    return "effort「\(effort)」は \(target) の選択肢にありません。" + selectableEfforts(of: unavailable)
  }

  static func selectableEfforts(of unavailable: HarnessUnavailableEffort) -> String {
    guard let selectable = unavailable.selectable else { return "" }
    guard !selectable.isEmpty else { return "このモデルは effort を変えられません。effort を省いてください。" }
    let values = selectable.map { HarnessTextSanitizer.sanitizeTitle($0) }
    return "選べる値: \(values.joined(separator: ", "))"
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
}
