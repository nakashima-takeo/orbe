import Foundation

/// Bidi 書式文字・制御文字の除去と URL / Console ソース向け単一行・資格情報剥離サニタイザ。
enum BrowserTextSanitizer {
  private static let maxURLSanitizeLength = 4096

  static func sanitize(
    _ raw: String,
    limit: Int,
    preservingNewlines: Bool,
    preservingTabs: Bool
  ) -> String {
    guard limit > 0, !raw.isEmpty else { return "" }
    let maxScanned = limit.multipliedReportingOverflow(by: 4).overflow ? Int.max : limit * 4
    var result = ""
    let capacityHint = raw.utf8.withContiguousStorageIfAvailable(\.count) ?? raw.utf16.count
    result.reserveCapacity(min(capacityHint, maxScanned))
    var count = 0
    var scanned = 0
    for scalar in raw.unicodeScalars {
      if count >= limit || scanned >= maxScanned { break }
      scanned += 1
      let props = scalar.properties
      if props.isBidiControl { continue }
      switch props.generalCategory {
      case .control:
        if (preservingNewlines && scalar == "\n") || (preservingTabs && scalar == "\t") {
          result.unicodeScalars.append(scalar)
          count += 1
        }
      case .lineSeparator, .paragraphSeparator:
        if preservingNewlines {
          result.append("\n")
          count += 1
        }
      default:
        result.unicodeScalars.append(scalar)
        count += 1
      }
    }
    return result
  }

  /// 単一行サニタイズ後に URL 認証情報（`user:password@`）を剥離し、上限長へ収める。
  static func sanitizeURLString(_ raw: String, limit: Int) -> String {
    guard !raw.isEmpty else { return "" }
    let cleaned = sanitize(
      raw, limit: max(limit, maxURLSanitizeLength), preservingNewlines: false,
      preservingTabs: false)
    let stripped = stripCredentialsIfURL(cleaned)
    return sanitize(stripped, limit: limit, preservingNewlines: false, preservingTabs: false)
  }

  /// Console `source` の単一行サニタイズと末尾 `:line:col` 分離後の資格情報剥離を行う。
  static func sanitizeConsoleSource(_ raw: String, limit: Int) -> String {
    guard !raw.isEmpty else { return "" }
    let cleaned = sanitize(
      raw, limit: max(limit, maxURLSanitizeLength), preservingNewlines: false,
      preservingTabs: false)
    let (base, suffix) = splitTrailingLineColumn(cleaned)
    let stripped = stripCredentialsIfURL(base)
    let combined = suffix.isEmpty ? stripped : "\(stripped)\(suffix)"
    return sanitize(combined, limit: limit, preservingNewlines: false, preservingTabs: false)
  }

  private static func splitTrailingLineColumn(_ text: String) -> (String, String) {
    let scalars = text.unicodeScalars
    guard let colStart = consumeTrailingASCIIDigits(in: scalars, before: scalars.endIndex),
      colStart > scalars.startIndex
    else { return (text, "") }
    let secondColon = scalars.index(before: colStart)
    guard scalars[secondColon] == ":" else { return (text, "") }
    guard let lineStart = consumeTrailingASCIIDigits(in: scalars, before: secondColon),
      lineStart > scalars.startIndex
    else { return (text, "") }
    let firstColon = scalars.index(before: lineStart)
    guard scalars[firstColon] == ":" else { return (text, "") }
    return (String(scalars[..<firstColon]), String(scalars[firstColon...]))
  }

  private static func consumeTrailingASCIIDigits(
    in scalars: String.UnicodeScalarView, before end: String.UnicodeScalarView.Index
  ) -> String.UnicodeScalarView.Index? {
    var idx = end
    while idx > scalars.startIndex {
      let prev = scalars.index(before: idx)
      let scalar = scalars[prev]
      guard scalar >= "0" && scalar <= "9" else { break }
      idx = prev
    }
    return idx < end ? idx : nil
  }

  private static func stripCredentialsIfURL(_ text: String) -> String {
    guard text.contains("@") else { return text }
    if let parsed = URL(string: text) {
      return BrowserURLInput.strippingCredentials(parsed).absoluteString
    }
    guard let schemeEnd = text.range(of: "://") else { return text }
    let rest = text[schemeEnd.upperBound...]
    let authorityEnd = rest.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" } ?? text.endIndex
    let authority = text[schemeEnd.upperBound..<authorityEnd]
    guard authority.contains("@"),
      let parsedAuthority = URL(string: String(text[..<authorityEnd]))
    else { return text }
    let strippedPrefix = BrowserURLInput.strippingCredentials(parsedAuthority).absoluteString
    return "\(strippedPrefix)\(text[authorityEnd...])"
  }
}
