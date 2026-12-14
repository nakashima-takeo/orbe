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
    let scanned: Int
  }

  private static func classifyTitleScalar(_ scalar: UnicodeScalar) -> TitleScalarAction {
    let props = scalar.properties
    if isInlineBreak(scalar, category: props.generalCategory) { return .space }
    if isDocumentHiddenScalar(scalar) { return .ignore }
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

  /// ANSI/CR/Bidi/Tag/不要制御文字を無害化し、バイト数・行数・走査上限に達した時点で早期打ち切りする。
  static func sanitizeOutputResult(
    _ raw: String,
    maxBytes: Int,
    maxLines: Int,
    maxScanned: Int? = nil
  ) -> BoundedOutputResult {
    guard !raw.isEmpty else {
      return BoundedOutputResult(text: "", bytes: 0, lines: 0, truncated: false, scanned: 0)
    }
    let defaultMaxScanned =
      maxBytes > 0
      ? (maxBytes.multipliedReportingOverflow(by: 8).overflow ? Int.max : maxBytes * 8)
      : 0
    let effectiveMaxScanned = maxScanned ?? defaultMaxScanned
    guard maxBytes > 0, maxLines > 0, effectiveMaxScanned > 0 else {
      return BoundedOutputResult(text: "", bytes: 0, lines: 0, truncated: true, scanned: 0)
    }
    var builder = BoundedOutputBuilder(
      maxBytes: maxBytes,
      maxLines: maxLines,
      maxScanned: effectiveMaxScanned,
      capacity: min(raw.utf8.count, maxBytes)
    )
    builder.feed(raw)
    return builder.finish()
  }

  private static func filteredOutputScalar(_ scalar: UnicodeScalar) -> UnicodeScalar? {
    if isDocumentHiddenScalar(scalar) { return nil }
    switch scalar.properties.generalCategory {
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

  static func skipEscapeSequence(
    in scalars: String.UnicodeScalarView,
    from start: String.UnicodeScalarView.Index,
    scanned: inout Int,
    maxScanned: Int
  ) -> String.UnicodeScalarView.Index {
    let next = scalars.index(after: start)
    guard next < scalars.endIndex, scanned < maxScanned else { return next }
    let scannedAfterESC = scanned
    scanned += 1
    let lead = scalars[next].value
    switch lead {
    case 0x5B:  // CSI: ESC [
      return skipCSI(
        in: scalars, from: scalars.index(after: next), scanned: &scanned, maxScanned: maxScanned)
    case 0x5D:  // OSC: ESC ]
      if let end = skipStringTerminated(
        in: scalars, from: scalars.index(after: next), allowBEL: true,
        scanned: &scanned, maxScanned: maxScanned)
      {
        return end
      }
      scanned = scannedAfterESC
      return next
    case 0x50, 0x58, 0x5E, 0x5F:  // DCS, SOS, PM, APC
      if let end = skipStringTerminated(
        in: scalars, from: scalars.index(after: next), allowBEL: false,
        scanned: &scanned, maxScanned: maxScanned)
      {
        return end
      }
      scanned = scannedAfterESC
      return next
    case 0x20...0x2F:
      var cursor = scalars.index(after: next)
      while cursor < scalars.endIndex, scanned < maxScanned,
        (0x20...0x2F).contains(scalars[cursor].value)
      {
        cursor = scalars.index(after: cursor)
        scanned += 1
      }
      if scanned < maxScanned, cursor < scalars.endIndex {
        scanned += 1
        return scalars.index(after: cursor)
      }
      return cursor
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
    if cursor < scalars.endIndex, scanned < maxScanned,
      (0x40...0x7E).contains(scalars[cursor].value)
    {
      scanned += 1
      return scalars.index(after: cursor)
    }
    return cursor
  }

  /// ECMA-48 に準拠し、`CAN`/`SUB`/単独 `ESC`/改行で中断する。正当終端（`allowBEL` 時 BEL または ST `ESC \`）が
  /// 見つからないまま中断・EOF・`maxScanned` に達した場合は `nil` を返し、呼出元で開始 `ESC` 単体のみスキップする。
  private static func skipStringTerminated(
    in scalars: String.UnicodeScalarView,
    from start: String.UnicodeScalarView.Index,
    allowBEL: Bool,
    scanned: inout Int,
    maxScanned: Int
  ) -> String.UnicodeScalarView.Index? {
    var cursor = start
    while cursor < scalars.endIndex, scanned < maxScanned {
      let value = scalars[cursor].value
      scanned += 1
      if allowBEL, value == 0x07 { return scalars.index(after: cursor) }
      if value == 0x1B {
        let afterESC = scalars.index(after: cursor)
        if afterESC < scalars.endIndex, scanned < maxScanned, scalars[afterESC].value == 0x5C {
          scanned += 1
          return scalars.index(after: afterESC)
        }
        return nil
      }
      if value == 0x18 || value == 0x1A || value == 0x0A || value == 0x0D {
        return nil
      }
      cursor = scalars.index(after: cursor)
    }
    return nil
  }
}

extension HarnessTextSanitizer {
  /// 複数断片を結合前に逐次無害化し、バイト数・行数・走査スカラ上限で早期打ち切りするビルダ。
  struct BoundedOutputBuilder {
    let maxBytes: Int
    let maxLines: Int
    let maxScanned: Int
    private var output = String.UnicodeScalarView()
    private(set) var usedBytes = 0
    private(set) var lines = 0
    private(set) var scanned = 0
    private(set) var truncated = false
    private var atLineStart = true
    private var pendingCR = false

    init(maxBytes: Int, maxLines: Int, maxScanned: Int, capacity: Int = 0) {
      self.maxBytes = maxBytes
      self.maxLines = maxLines
      self.maxScanned = maxScanned
      if capacity > 0 {
        self.output.reserveCapacity(capacity)
      }
    }

    mutating func feed(_ raw: String) {
      guard !truncated, !raw.isEmpty else { return }
      guard maxBytes > 0, maxLines > 0, maxScanned > 0 else {
        truncated = true
        return
      }
      let scalars = raw.unicodeScalars
      var index = scalars.startIndex
      while index < scalars.endIndex {
        guard scanned < maxScanned else {
          truncated = true
          return
        }
        guard let next = step(in: scalars, at: index) else {
          truncated = true
          return
        }
        index = next
      }
    }

    mutating func finish() -> BoundedOutputResult {
      if truncated, output.last == "\n" {
        output.removeLast()
        usedBytes = max(0, usedBytes - 1)
      }
      return BoundedOutputResult(
        text: String(output), bytes: usedBytes, lines: lines,
        truncated: truncated, scanned: scanned)
    }

    private mutating func step(
      in scalars: String.UnicodeScalarView,
      at index: String.UnicodeScalarView.Index
    ) -> String.UnicodeScalarView.Index? {
      let scalar = scalars[index]
      scanned += 1
      if pendingCR {
        pendingCR = false
        if scalar == "\n" {
          return append("\n") ? scalars.index(after: index) : nil
        }
      }
      if scalar.value == 0x1B {
        return HarnessTextSanitizer.skipEscapeSequence(
          in: scalars, from: index, scanned: &scanned, maxScanned: maxScanned)
      }
      if scalar == "\r" {
        pendingCR = true
        return scalars.index(after: index)
      }
      let next = scalars.index(after: index)
      guard let kept = HarnessTextSanitizer.filteredOutputScalar(scalar) else { return next }
      return append(kept) ? next : nil
    }

    private mutating func append(_ scalar: UnicodeScalar) -> Bool {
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
  }
}
