import Foundation

/// タイトルの制御文字・Bidi 無害化、端末出力の ANSI/CR 除去、承認プレビューの無害化・整形を担う。
/// 確定履歴の Markdown 本文や diff の `oldText` / `newText` には適用せず原本を保持する。
enum HarnessTextSanitizer {
  static let defaultTitleLimit = 200
  static let maxToolTitleLimit = 500

  static func isTagScalar(_ scalar: UnicodeScalar) -> Bool {
    (0xE0000...0xE007F).contains(scalar.value)
  }

  static func sanitizeTitle(_ raw: String, limit: Int = defaultTitleLimit) -> String {
    sanitizeTitleResult(raw, limit: limit).text
  }

  static func sanitizeTitleResult(
    _ raw: String,
    limit: Int = defaultTitleLimit
  ) -> (text: String, truncated: Bool) {
    guard !raw.isEmpty else { return ("", false) }
    guard limit > 0 else { return ("", true) }
    let maxScanned = limit.multipliedReportingOverflow(by: 8).overflow ? Int.max : limit * 8
    var scalars: [UnicodeScalar] = []
    let estimatedCount = raw.utf8.withContiguousStorageIfAvailable(\.count) ?? raw.utf16.count
    scalars.reserveCapacity(min(estimatedCount, limit))
    let view = raw.unicodeScalars
    var index = view.startIndex
    var scanned = 0
    var pendingSpace = false

    while index < view.endIndex {
      if scanned >= maxScanned { return (trimmedTitle(scalars), true) }
      let scalar = view[index]
      scanned += 1
      if scalar.value == 0x1B {
        index = skipEscapeSequence(
          in: view, from: index, scanned: &scanned, maxScanned: maxScanned)
        continue
      }
      index = view.index(after: index)
      if scalars.isEmpty && CharacterSet.whitespacesAndNewlines.contains(scalar) { continue }
      switch classifyTitleScalar(scalar) {
      case .ignore:
        continue
      case .space:
        if !scalars.isEmpty { pendingSpace = true }
      case .keep(let kept):
        if !appendTitleScalar(kept, limit: limit, scalars: &scalars, pendingSpace: &pendingSpace) {
          return (trimmedTitle(scalars), true)
        }
      }
    }

    return (trimmedTitle(scalars), false)
  }

  private enum TitleScalarAction {
    case ignore
    case space
    case keep(UnicodeScalar)
  }

  struct BoundedOutputResult: Equatable, Sendable {
    let text: String
    let bytes: Int
    let lines: Int
    let truncated: Bool
  }

  private static func classifyTitleScalar(_ scalar: UnicodeScalar) -> TitleScalarAction {
    if isTagScalar(scalar) { return .ignore }
    let props = scalar.properties
    if props.isBidiControl { return .ignore }
    if isInlineBreak(scalar, category: props.generalCategory) { return .space }
    if props.generalCategory == .control { return .ignore }
    return .keep(scalar)
  }

  private static func appendTitleScalar(
    _ scalar: UnicodeScalar,
    limit: Int,
    scalars: inout [UnicodeScalar],
    pendingSpace: inout Bool
  ) -> Bool {
    if pendingSpace, scalars.count < limit {
      scalars.append(" ")
      pendingSpace = false
    }
    if scalars.count >= limit {
      return CharacterSet.whitespacesAndNewlines.contains(scalar)
    }
    scalars.append(scalar)
    return true
  }

  private static func trimmedTitle(_ scalars: [UnicodeScalar]) -> String {
    String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  static func sanitizeOptionalTitle(_ raw: String?, limit: Int = defaultTitleLimit) -> String? {
    guard let raw else { return nil }
    let cleaned = sanitizeTitle(raw, limit: limit)
    return cleaned.isEmpty ? nil : cleaned
  }

  static func sanitizeErrorMessage(_ raw: String, fallback: String) -> String {
    let capped = String(raw.unicodeScalars.prefix(maxToolTitleLimit * 16))
    let cleaned = sanitizeOutput(capped)
    return sanitizeOptionalTitle(cleaned, limit: maxToolTitleLimit) ?? fallback
  }

  static func sanitizeOutput(_ raw: String) -> String {
    sanitizeOutputResult(raw, maxBytes: Int.max, maxLines: Int.max).text
  }

  /// ANSI/CR/Bidi/Tag/不要制御文字を無害化し、バイト数・行数上限に達した時点で早期打ち切りする。
  static func sanitizeOutputResult(
    _ raw: String,
    maxBytes: Int,
    maxLines: Int
  ) -> BoundedOutputResult {
    guard !raw.isEmpty else {
      return BoundedOutputResult(text: "", bytes: 0, lines: 0, truncated: false)
    }
    guard maxBytes > 0, maxLines > 0 else {
      return BoundedOutputResult(text: "", bytes: 0, lines: 0, truncated: true)
    }
    let maxScanned =
      maxBytes.multipliedReportingOverflow(by: 8).overflow ? Int.max : maxBytes * 8
    var state = BoundedOutputState(
      maxBytes: maxBytes,
      maxLines: maxLines,
      capacity: min(raw.utf8.count, maxBytes)
    )
    let scalars = raw.unicodeScalars
    var index = scalars.startIndex
    var scanned = 0

    while index < scalars.endIndex {
      if scanned >= maxScanned { return state.finish(truncated: true) }
      let scalar = scalars[index]
      scanned += 1
      if scalar.value == 0x1B {
        index = skipEscapeSequence(
          in: scalars, from: index, scanned: &scanned, maxScanned: maxScanned)
        continue
      }
      if scalar == "\r" {
        let next = scalars.index(after: index)
        if next < scalars.endIndex, scalars[next] == "\n" {
          index = scalars.index(after: next)
          if !state.append("\n") { return state.finish(truncated: true) }
        } else {
          index = next
        }
        continue
      }
      index = scalars.index(after: index)
      guard let kept = filteredOutputScalar(scalar) else { continue }
      if !state.append(kept) { return state.finish(truncated: true) }
    }
    return state.finish(truncated: false)
  }

  private struct BoundedOutputState {
    let maxBytes: Int
    let maxLines: Int
    var output = String.UnicodeScalarView()
    var usedBytes = 0
    var lines = 0
    var atLineStart = true

    init(maxBytes: Int, maxLines: Int, capacity: Int) {
      self.maxBytes = maxBytes
      self.maxLines = maxLines
      self.output.reserveCapacity(capacity)
    }

    mutating func append(_ scalar: UnicodeScalar) -> Bool {
      let byteCount = scalar.utf8.count
      guard usedBytes + byteCount <= maxBytes else { return false }
      if atLineStart {
        guard lines < maxLines else { return false }
        lines += 1
        atLineStart = false
      }
      output.append(scalar)
      usedBytes += byteCount
      if scalar == "\n" { atLineStart = true }
      return true
    }

    mutating func finish(truncated: Bool) -> BoundedOutputResult {
      if truncated, output.last == "\n" {
        output.removeLast()
        usedBytes = max(0, usedBytes - 1)
      }
      return BoundedOutputResult(
        text: String(output), bytes: usedBytes, lines: lines, truncated: truncated)
    }
  }

  private static func filteredOutputScalar(_ scalar: UnicodeScalar) -> UnicodeScalar? {
    if isTagScalar(scalar) { return nil }
    let props = scalar.properties
    if props.isBidiControl { return nil }
    switch props.generalCategory {
    case .control:
      return (scalar == "\n" || scalar == "\t") ? scalar : nil
    case .lineSeparator, .paragraphSeparator:
      return "\n"
    default:
      return scalar
    }
  }

  private static func isInlineBreak(
    _ scalar: UnicodeScalar,
    category: Unicode.GeneralCategory
  ) -> Bool {
    if scalar == "\n" || scalar == "\r" || scalar == "\t" { return true }
    return category == .lineSeparator || category == .paragraphSeparator
  }

  private static func skipEscapeSequence(
    in scalars: String.UnicodeScalarView,
    from start: String.UnicodeScalarView.Index,
    scanned: inout Int,
    maxScanned: Int
  ) -> String.UnicodeScalarView.Index {
    let next = scalars.index(after: start)
    guard next < scalars.endIndex else { return next }
    scanned += 1
    let lead = scalars[next].value
    switch lead {
    case 0x5B:  // CSI: ESC [
      return skipCSI(
        in: scalars, from: scalars.index(after: next), scanned: &scanned, maxScanned: maxScanned)
    case 0x5D:  // OSC: ESC ]
      return skipStringTerminated(
        in: scalars, from: scalars.index(after: next), allowBEL: true,
        scanned: &scanned, maxScanned: maxScanned)
    case 0x50, 0x58, 0x5E, 0x5F:  // DCS, SOS, PM, APC
      return skipStringTerminated(
        in: scalars, from: scalars.index(after: next), allowBEL: false,
        scanned: &scanned, maxScanned: maxScanned)
    case 0x20...0x2F:
      var cursor = scalars.index(after: next)
      while cursor < scalars.endIndex, scanned < maxScanned,
        (0x20...0x2F).contains(scalars[cursor].value)
      {
        cursor = scalars.index(after: cursor)
        scanned += 1
      }
      return cursor < scalars.endIndex ? scalars.index(after: cursor) : cursor
    case 0x30...0x7E:
      return scalars.index(after: next)
    default:
      return next
    }
  }

  private static func skipCSI(
    in scalars: String.UnicodeScalarView,
    from start: String.UnicodeScalarView.Index,
    scanned: inout Int,
    maxScanned: Int
  ) -> String.UnicodeScalarView.Index {
    var cursor = start
    while cursor < scalars.endIndex, scanned < maxScanned,
      (0x30...0x3F).contains(scalars[cursor].value)
    {
      cursor = scalars.index(after: cursor)
      scanned += 1
    }
    while cursor < scalars.endIndex, scanned < maxScanned,
      (0x20...0x2F).contains(scalars[cursor].value)
    {
      cursor = scalars.index(after: cursor)
      scanned += 1
    }
    if cursor < scalars.endIndex, (0x40...0x7E).contains(scalars[cursor].value) {
      scanned += 1
      return scalars.index(after: cursor)
    }
    return cursor
  }

  private static func skipStringTerminated(
    in scalars: String.UnicodeScalarView,
    from start: String.UnicodeScalarView.Index,
    allowBEL: Bool,
    scanned: inout Int,
    maxScanned: Int
  ) -> String.UnicodeScalarView.Index {
    var cursor = start
    while cursor < scalars.endIndex, scanned < maxScanned {
      let value = scalars[cursor].value
      scanned += 1
      if allowBEL, value == 0x07 { return scalars.index(after: cursor) }
      if value == 0x1B {
        let next = scalars.index(after: cursor)
        if next < scalars.endIndex, scalars[next].value == 0x5C {
          scanned += 1
          return scalars.index(after: next)
        }
      }
      cursor = scalars.index(after: cursor)
    }
    return cursor
  }
}
