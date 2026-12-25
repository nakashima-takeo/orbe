import Foundation

enum HarnessPermissionPresentation {
  static func visibleContent(for permission: HarnessPermissionInquiry) -> [HarnessACPToolContent] {
    permission.content.filter { block in
      switch block {
      case .diff: true
      case .text(let text): !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      }
    }
  }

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
