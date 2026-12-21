import Foundation

/// 権限申請カードの見出し・補足タイトル・確認材料ラベルを導く純関数群。
enum HarnessPermissionPresentation {
  /// プレビュー面へ表示する確認材料（空の `.text` を除く）。
  static func visibleContent(for permission: HarnessPermissionInquiry) -> [HarnessACPToolContent] {
    permission.content.filter { block in
      switch block {
      case .diff: true
      case .text(let text): !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      }
    }
  }

  /// 種別と確認材料から導く自然文見出しキー。未知文字列は汎用見出しへ丸める。
  static func headingKey(kind: String?, hasDiff: Bool) -> L10nKey {
    let normalized = kind?.lowercased()
    if hasDiff && normalized == "execute" { return .harnessPermissionHeadingEditAndExecute }
    if hasDiff || normalized == "edit" { return .harnessPermissionHeadingEdit }
    switch normalized {
    case "execute": return .harnessPermissionHeadingExecute
    case "delete": return .harnessPermissionHeadingDelete
    case "move": return .harnessPermissionHeadingMove
    case "read": return .harnessPermissionHeadingRead
    case "search": return .harnessPermissionHeadingSearch
    case "fetch": return .harnessPermissionHeadingFetch
    default: return .harnessPermissionHeadingGeneric
    }
  }

  /// `headingKey(kind:hasDiff:)` が実際に専用見出しへ反映した `kind` のみ返す（見出しへ丸められた未知種別や
  /// `hasDiff == true` 時の `"delete"` 等は `nil` とし、補足タイトルの誤隠蔽を防ぐ）。
  private static func reflectedHeadingKind(kind: String?, hasDiff: Bool) -> String? {
    guard let normalized = kind?.lowercased() else { return nil }
    if hasDiff {
      return (normalized == "edit" || normalized == "execute") ? normalized : nil
    }
    switch normalized {
    case "edit", "execute", "delete", "move", "read", "search", "fetch":
      return normalized
    default:
      return nil
    }
  }

  static func headingKey(for permission: HarnessPermissionInquiry) -> L10nKey {
    let hasDiff = visibleContent(for: permission).contains {
      if case .diff = $0 { true } else { false }
    }
    return headingKey(kind: permission.kind, hasDiff: hasDiff)
  }

  /// 確認材料と厳密重複しない `permission.title`（無害化・全文保持）。確認材料が無い場合は常に返す。
  static func supplementaryTitle(
    for permission: HarnessPermissionInquiry,
    visibleContent: [HarnessACPToolContent]
  ) -> String? {
    let sanitized = HarnessTextSanitizer.sanitizeApprovalSingleLine(
      permission.title, limit: HarnessTextSanitizer.maxToolTitleLimit)
    guard !sanitized.isEmpty else { return nil }
    guard !visibleContent.isEmpty else { return sanitized }

    let hasDiff = visibleContent.contains {
      if case .diff = $0 { true } else { false }
    }
    let reflectedKind = reflectedHeadingKind(kind: permission.kind, hasDiff: hasDiff)
    let lowered = sanitized.lowercased()
    if lowered == "tool"
      || lowered == reflectedKind
      || lowered
        == HarnessToolEntry.displayVerb(kind: reflectedKind, hasDiff: hasDiff)
        .lowercased()
    {
      return nil
    }

    for block in visibleContent {
      switch block {
      case .text(let body):
        if body.trimmingCharacters(in: .whitespacesAndNewlines) == sanitized {
          return nil
        }
      case .diff(let path, _, _):
        let safePath = HarnessTextSanitizer.sanitizeApprovalIdentifier(
          path, limit: HarnessTextSanitizer.maxToolTitleLimit)
        if !safePath.isEmpty,
          sanitized == safePath || (!sanitized.contains("/") && safePath.hasSuffix("/\(sanitized)"))
        {
          return nil
        }
      }
    }
    return sanitized
  }

  static func textSectionLabel(for permission: HarnessPermissionInquiry) -> String {
    HarnessToolEntry.displayVerb(kind: permission.kind, hasDiff: false)
  }

  static func isCommandExecution(for permission: HarnessPermissionInquiry) -> Bool {
    permission.kind?.lowercased() == "execute"
  }

  static func diffSectionPath(for rawPath: String) -> String {
    let sanitized = HarnessTextSanitizer.sanitizeApprovalIdentifier(
      rawPath, limit: HarnessTextSanitizer.maxToolTitleLimit)
    return sanitized.isEmpty ? "Diff" : sanitized
  }
}
