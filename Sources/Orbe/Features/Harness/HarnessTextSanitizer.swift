import Foundation

/// タイトルの制御文字・Bidi 無害化、端末出力の ANSI/CR 除去、承認プレビューの無害化・整形を担う。
/// 確定履歴の Markdown 本文や diff の `oldText` / `newText` には適用せず原本を保持する。
enum HarnessTextSanitizer {
  static let defaultTitleLimit = 200
  static let maxToolTitleLimit = 500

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
    var scanned = 0
    var pendingSpace = false

    for scalar in raw.unicodeScalars {
      if scanned >= maxScanned { return (trimmedTitle(scalars), true) }
      scanned += 1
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

  private static func classifyTitleScalar(_ scalar: UnicodeScalar) -> TitleScalarAction {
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
    guard !raw.isEmpty else { return "" }
    let input = Array(raw.unicodeScalars)
    var output = String.UnicodeScalarView()
    output.reserveCapacity(input.count)
    var index = 0

    while index < input.count {
      let scalar = input[index]
      if scalar.value == 0x1B {
        index = skipEscapeSequence(in: input, from: index)
        continue
      }
      if scalar == "\r" {
        if index + 1 < input.count, input[index + 1] == "\n" {
          output.append("\n")
          index += 2
        } else {
          index += 1
        }
        continue
      }
      let props = scalar.properties
      if props.isBidiControl {
        index += 1
        continue
      }
      switch props.generalCategory {
      case .control:
        if scalar == "\n" || scalar == "\t" { output.append(scalar) }
      case .lineSeparator, .paragraphSeparator:
        output.append("\n")
      default:
        output.append(scalar)
      }
      index += 1
    }

    return String(output)
  }

  private static func isInlineBreak(
    _ scalar: UnicodeScalar,
    category: Unicode.GeneralCategory
  ) -> Bool {
    if scalar == "\n" || scalar == "\r" || scalar == "\t" { return true }
    return category == .lineSeparator || category == .paragraphSeparator
  }

  private static func skipEscapeSequence(in input: [UnicodeScalar], from start: Int) -> Int {
    let next = start + 1
    guard next < input.count else { return next }
    let lead = input[next].value
    switch lead {
    case 0x5B:  // CSI: ESC [
      return skipCSI(in: input, from: next + 1)
    case 0x5D:  // OSC: ESC ]
      return skipStringTerminated(in: input, from: next + 1, allowBEL: true)
    case 0x50, 0x58, 0x5E, 0x5F:  // DCS, SOS, PM, APC
      return skipStringTerminated(in: input, from: next + 1, allowBEL: false)
    case 0x20...0x2F:
      var cursor = next + 1
      while cursor < input.count, (0x20...0x2F).contains(input[cursor].value) {
        cursor += 1
      }
      return cursor < input.count ? cursor + 1 : cursor
    case 0x30...0x7E:
      return next + 1
    default:
      return next
    }
  }

  private static func skipCSI(in input: [UnicodeScalar], from start: Int) -> Int {
    var cursor = start
    while cursor < input.count, (0x30...0x3F).contains(input[cursor].value) {
      cursor += 1
    }
    while cursor < input.count, (0x20...0x2F).contains(input[cursor].value) {
      cursor += 1
    }
    if cursor < input.count, (0x40...0x7E).contains(input[cursor].value) {
      return cursor + 1
    }
    return cursor
  }

  private static func skipStringTerminated(
    in input: [UnicodeScalar],
    from start: Int,
    allowBEL: Bool
  ) -> Int {
    var cursor = start
    while cursor < input.count {
      let value = input[cursor].value
      if allowBEL, value == 0x07 { return cursor + 1 }
      if value == 0x1B, cursor + 1 < input.count, input[cursor + 1].value == 0x5C {
        return cursor + 2
      }
      cursor += 1
    }
    return cursor
  }
}
