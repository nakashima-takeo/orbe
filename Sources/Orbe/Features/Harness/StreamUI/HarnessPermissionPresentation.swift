import Foundation

enum HarnessPermissionPresentation {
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
    headingKey(kind: permission.kind, hasDiff: permission.materials.firstDiff != nil)
  }

  static func supplementaryTitle(for permission: HarnessPermissionInquiry) -> String? {
    let materials = permission.materials.items
    let sanitized = HarnessTextSanitizer.sanitizeApprovalSingleLine(
      permission.title, limit: HarnessTextSanitizer.maxToolTitleLimit)
    guard !sanitized.isEmpty else { return nil }
    guard !materials.isEmpty else { return sanitized }

    let hasDiff = permission.materials.firstDiff != nil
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

    for material in materials {
      switch material {
      case .command(let body), .text(let body):
        if isTitle(sanitized, fullyVisibleIn: body.text) { return nil }
      case .diff(let diff):
        if !diff.path.isEmpty,
          sanitized == diff.path
            || (!sanitized.contains("/") && diff.path.hasSuffix("/\(sanitized)"))
        {
          return nil
        }
      }
    }
    return sanitized
  }

  /// 題名と同じ文でも、途中に空行があれば題名を残す。本文はスクロール領域に入り、空行の先に続きがあることが見えないため。
  private static func isTitle(_ title: String, fullyVisibleIn text: String) -> Bool {
    let singleLine = HarnessTextSanitizer.sanitizeApprovalSingleLineResult(
      text.trimmingCharacters(in: .whitespacesAndNewlines),
      limit: HarnessTextSanitizer.maxToolTitleLimit)
    guard singleLine.text == title, !singleLine.truncated else { return false }
    let isBlank = { (line: Substring) in line.allSatisfy(\.isWhitespace) }
    return !text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
      .reversed().drop(while: isBlank).contains(where: isBlank)
  }

  static func sectionLabel(for permission: HarnessPermissionInquiry) -> String {
    HarnessToolEntry.displayVerb(kind: permission.kind, hasDiff: false)
  }

  static func diffSectionPath(for path: String) -> String {
    path.isEmpty ? "Diff" : path
  }
}
