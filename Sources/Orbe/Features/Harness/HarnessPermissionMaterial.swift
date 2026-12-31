import Foundation

struct HarnessPermissionText: Equatable, Sendable {
  let text: String
  let isTruncated: Bool
}

struct HarnessPermissionDiff: Equatable, Sendable {
  let path: String
  let isPathTruncated: Bool
  let result: HarnessDiffResult

  var isTruncated: Bool {
    isPathTruncated || result.isInputTooLarge || result.truncatedRowCount > 0
      || result.hasTruncatedLine
  }
}

enum HarnessPermissionMaterial: Equatable, Sendable {
  case command(HarnessPermissionText)
  case diff(HarnessPermissionDiff)
  case text(HarnessPermissionText)
}

struct HarnessPermissionMaterials: Equatable, Sendable {
  static let maxItems = 16
  static let maxBytes = 64 * 1024
  static let maxArgumentsBytes = 16 * 1024

  private(set) var items: [HarnessPermissionMaterial] = []
  private(set) var omittedCount = 0
  let arguments: HarnessPermissionText?

  init(
    kind: String? = nil,
    content: [HarnessACPToolContent] = [],
    rawInput: HarnessJSONValue? = nil
  ) {
    arguments = rawInput.map {
      HarnessTextSanitizer.formatJSONPreview($0, maxBytes: Self.maxArgumentsBytes)
    }
    var remainingBytes = Self.maxBytes
    if kind?.lowercased() == "execute", let command = rawInput?["command"]?.stringValue {
      append(text: command, remainingBytes: &remainingBytes) { .command($0) }
    }
    for piece in content {
      switch piece {
      case .text(let raw):
        append(text: raw, remainingBytes: &remainingBytes) { .text($0) }
      case .diff(let path, let oldText, let newText):
        append(
          diffOf: path, oldText: oldText, newText: newText, remainingBytes: &remainingBytes)
      }
    }
  }

  var firstDiff: HarnessPermissionDiff? {
    for case .diff(let diff) in items { return diff }
    return nil
  }

  var hasCommand: Bool {
    items.contains { if case .command = $0 { true } else { false } }
  }

  private mutating func append(
    text raw: String,
    remainingBytes: inout Int,
    as makeMaterial: (HarnessPermissionText) -> HarnessPermissionMaterial
  ) {
    let safe = HarnessTextSanitizer.sanitizeMultilinePreview(raw, maxBytes: remainingBytes)
    let isBlank = safe.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    guard safe.isTruncated || !isBlank else { return }
    guard items.count < Self.maxItems else {
      omittedCount += 1
      return
    }
    remainingBytes -= safe.text.utf8.count
    items.append(makeMaterial(safe))
  }

  private mutating func append(
    diffOf path: String, oldText: String?, newText: String, remainingBytes: inout Int
  ) {
    guard items.count < Self.maxItems else {
      omittedCount += 1
      return
    }
    let safePath = HarnessTextSanitizer.sanitizeApprovalIdentifierResult(
      path, limit: HarnessTextSanitizer.maxToolTitleLimit)
    let result = HarnessDiffBuilder.build(
      oldText: oldText, newText: newText, maxBytes: remainingBytes, requiresExactChanges: true)
    remainingBytes -= result.rows.reduce(0) { $0 + ($1.lineText?.utf8.count ?? 0) }
    items.append(
      .diff(
        HarnessPermissionDiff(
          path: safePath.text, isPathTruncated: safePath.truncated, result: result)))
  }
}
