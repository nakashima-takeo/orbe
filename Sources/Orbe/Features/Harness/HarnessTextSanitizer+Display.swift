import Foundation

/// 不可視・偽装スカラー判定および `\u{XXXX}` 可視化（文書・厳格複数行・単一行コマンド／承認）の単一 SSOT。
extension HarnessTextSanitizer {
  static let defaultUntrustedDisplayScalars = 32_768

  struct UntrustedDisplayPreview: Equatable, Sendable {
    let text: String
    let truncated: Bool
    let containsHiddenCharacters: Bool
  }

  enum UntrustedDisplayMode: Equatable, Sendable {
    /// 設定画面の Markdown・文書プレビュー用。`\n`・`\t`・絵文字合成（ZWJ/VS15/VS16）・通常空白を許容し、CRLF を LF へ正規化する。
    case multilineDocument
    /// ツール実行承認 `.text` プレビュー・コード diff 用。`\n`・`\t`・ASCII 空白 `0x20` のみ許容し、CRLF を LF へ正規化する。
    case multilineStrict
    /// コマンド・承認タイトル・選択肢・パス・信頼対象識別子・JSON/モデル名判定用。ASCII 空白 `0x20` のみ許容し改行を含め全可視化する。
    case singleLineCommand
  }

  /// 絵文字合成（ZWJ / VS15 / VS16）を除いた不可視・偽装スカラーか判定する（除去系サニタイザと `.multilineDocument` 共用）。
  static func isDocumentHiddenScalar(_ scalar: UnicodeScalar) -> Bool {
    switch scalar.value {
    case 0x200D, 0xFE0E, 0xFE0F:
      return false
    case 0xFFF9...0xFFFB:
      return true
    default:
      break
    }
    if isTagScalar(scalar) { return true }
    let props = scalar.properties
    return props.isDefaultIgnorableCodePoint || props.isBidiControl
  }

  static func isHiddenOrSpoofingScalar(
    _ scalar: UnicodeScalar,
    mode: UntrustedDisplayMode
  ) -> Bool {
    switch mode {
    case .multilineDocument:
      if scalar == "\n" || scalar == "\t" { return false }
      if isDocumentHiddenScalar(scalar) { return true }
      switch scalar.properties.generalCategory {
      case .control, .lineSeparator, .paragraphSeparator:
        return true
      default:
        return false
      }
    case .multilineStrict:
      if scalar == "\n" || scalar == "\t" { return false }
      return isStrictHiddenOrSpoofingScalar(scalar)
    case .singleLineCommand:
      return isStrictHiddenOrSpoofingScalar(scalar)
    }
  }

  static func formatEscapedScalar(_ scalar: UnicodeScalar) -> String {
    let hex = String(scalar.value, radix: 16, uppercase: true)
    if hex.count >= 4 { return "\\u{\(hex)}" }
    return "\\u{" + String(repeating: "0", count: 4 - hex.count) + hex + "}"
  }

  /// 未信頼・長文テキストを 1 パス走査で表示整形する。
  /// 出力スカラー数を `maxScalars` 以内で打ち切りつつ、全文内の不可視・偽装文字の有無も検出する。
  static func formatForUntrustedDisplay(
    _ raw: String,
    maxScalars: Int = defaultUntrustedDisplayScalars,
    mode: UntrustedDisplayMode = .multilineDocument
  ) -> UntrustedDisplayPreview {
    guard !raw.isEmpty else {
      return UntrustedDisplayPreview(text: "", truncated: false, containsHiddenCharacters: false)
    }
    let scalars = raw.unicodeScalars
    var output = String.UnicodeScalarView()
    output.reserveCapacity(min(raw.utf8.count, max(maxScalars, 0)))
    var emitted = 0
    var truncated = false
    var containsHidden = false
    var index = scalars.startIndex

    while index < scalars.endIndex {
      let step = nextDisplayStep(in: scalars, at: index, mode: mode)
      index = step.nextIndex
      if step.piece.isHidden { containsHidden = true }
      if !truncated,
        !appendDisplayPiece(step.piece, maxScalars: maxScalars, to: &output, emitted: &emitted)
      {
        truncated = true
      }
      if truncated && containsHidden { break }
    }
    return UntrustedDisplayPreview(
      text: String(output), truncated: truncated, containsHiddenCharacters: containsHidden)
  }

  /// 承認 UI・信頼対象識別子向けの単一行可視化。ASCII 空白 `0x20` のみ前後 trim し、
  /// 制御・不可視・非 ASCII 空白を `.singleLineCommand` で `\u{XXXX}` 可視化する（既変換文字列に冪等）。
  static func sanitizeApprovalSingleLine(
    _ raw: String,
    limit: Int = defaultTitleLimit
  ) -> String {
    sanitizeApprovalSingleLineResult(raw, limit: limit).text
  }

  static func sanitizeOptionalApprovalSingleLine(
    _ raw: String?,
    limit: Int = defaultTitleLimit
  ) -> String? {
    guard let raw else { return nil }
    let cleaned = sanitizeApprovalSingleLine(raw, limit: limit)
    return cleaned.isEmpty ? nil : cleaned
  }

  static func sanitizeApprovalSingleLineResult(
    _ raw: String,
    limit: Int = defaultTitleLimit
  ) -> (text: String, truncated: Bool) {
    guard !raw.isEmpty else { return ("", false) }
    guard limit > 0 else {
      return ("", raw.unicodeScalars.contains { $0.value != 0x20 })
    }
    let maxScanned = limit.multipliedReportingOverflow(by: 8).overflow ? Int.max : limit * 8
    let view = raw.unicodeScalars
    var index = view.startIndex
    var scanned = 0

    while index < view.endIndex, view[index].value == 0x20 {
      if scanned >= maxScanned { return ("", true) }
      scanned += 1
      index = view.index(after: index)
    }
    guard index < view.endIndex else { return ("", false) }

    var output = String.UnicodeScalarView()
    output.reserveCapacity(min(raw.utf8.count, limit))
    var emitted = 0
    var pendingSpaces = 0

    while index < view.endIndex {
      if scanned >= maxScanned { return (String(output), true) }
      let scalar = view[index]
      scanned += 1
      index = view.index(after: index)

      if scalar.value == 0x20 {
        pendingSpaces += 1
        continue
      }
      if !appendApprovalScalar(
        scalar, limit: limit, output: &output, emitted: &emitted, pendingSpaces: &pendingSpaces)
      {
        return (String(output), true)
      }
    }
    return (String(output), false)
  }

  private enum DisplayPiece {
    case scalar(UnicodeScalar)
    case hidden(UnicodeScalar)

    var isHidden: Bool {
      if case .hidden = self { return true }
      return false
    }
  }

  private static func isStrictHiddenOrSpoofingScalar(_ scalar: UnicodeScalar) -> Bool {
    if isTagScalar(scalar) || (0xFFF9...0xFFFB).contains(scalar.value) { return true }
    let props = scalar.properties
    if props.isDefaultIgnorableCodePoint || props.isBidiControl { return true }
    switch props.generalCategory {
    case .control, .format, .lineSeparator, .paragraphSeparator:
      return true
    case .spaceSeparator:
      return scalar.value != 0x20
    default:
      return false
    }
  }

  private static func nextDisplayStep(
    in scalars: String.UnicodeScalarView,
    at index: String.UnicodeScalarView.Index,
    mode: UntrustedDisplayMode
  ) -> (piece: DisplayPiece, nextIndex: String.UnicodeScalarView.Index) {
    let scalar = scalars[index]
    let next = scalars.index(after: index)
    if mode != .singleLineCommand, scalar == "\r", next < scalars.endIndex, scalars[next] == "\n" {
      return (.scalar("\n"), scalars.index(after: next))
    }
    return (
      isHiddenOrSpoofingScalar(scalar, mode: mode) ? .hidden(scalar) : .scalar(scalar), next
    )
  }

  private static func appendDisplayPiece(
    _ piece: DisplayPiece,
    maxScalars: Int,
    to output: inout String.UnicodeScalarView,
    emitted: inout Int
  ) -> Bool {
    switch piece {
    case .scalar(let scalar):
      guard emitted + 1 <= maxScalars else { return false }
      output.append(scalar)
      emitted += 1
      return true
    case .hidden(let scalar):
      let escaped = formatEscapedScalar(scalar).unicodeScalars
      let count = escaped.count
      guard emitted + count <= maxScalars else { return false }
      output.append(contentsOf: escaped)
      emitted += count
      return true
    }
  }

  private static func appendApprovalScalar(
    _ scalar: UnicodeScalar,
    limit: Int,
    output: inout String.UnicodeScalarView,
    emitted: inout Int,
    pendingSpaces: inout Int
  ) -> Bool {
    let escaped =
      isHiddenOrSpoofingScalar(scalar, mode: .singleLineCommand)
      ? formatEscapedScalar(scalar) : nil
    let pieceCount = escaped?.unicodeScalars.count ?? 1
    guard emitted + pendingSpaces + pieceCount <= limit else { return false }
    if pendingSpaces > 0 {
      for _ in 0..<pendingSpaces { output.append(" ") }
      emitted += pendingSpaces
      pendingSpaces = 0
    }
    if let escaped {
      output.append(contentsOf: escaped.unicodeScalars)
    } else {
      output.append(scalar)
    }
    emitted += pieceCount
    return true
  }
}
