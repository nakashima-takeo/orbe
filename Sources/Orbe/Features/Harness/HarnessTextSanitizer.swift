import Foundation

enum HarnessTextSanitizer {
  static let defaultTitleLimit = TextSanitizer.defaultTitleLimit
  static let maxToolTitleLimit = 500

  struct BoundedOutputResult: Equatable, Sendable {
    let text: String
    let bytes: Int
    let lines: Int
    let truncated: Bool
    let scanned: Int
  }

  static func sanitizeTitle(_ raw: String, limit: Int = defaultTitleLimit) -> String {
    TextSanitizer.sanitizeTitle(raw, limit: limit)
  }

  static func sanitizeOptionalTitle(_ raw: String?, limit: Int = defaultTitleLimit) -> String? {
    TextSanitizer.sanitizeOptionalTitle(raw, limit: limit)
  }

  static func sanitizeErrorMessage(_ raw: String, fallback: String) -> String {
    let capped = String(raw.unicodeScalars.prefix(maxToolTitleLimit * 16))
    let cleaned = sanitizeOutput(capped)
    return sanitizeOptionalTitle(cleaned, limit: maxToolTitleLimit) ?? fallback
  }

  static func sanitizeOutput(_ raw: String) -> String {
    sanitizeOutputResult(raw, maxBytes: Int.max, maxLines: Int.max).text
  }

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
    if TextSanitizer.isDocumentHiddenScalar(scalar) { return nil }
    switch scalar.properties.generalCategory {
    case .control:
      return (scalar == "\n" || scalar == "\t") ? scalar : nil
    case .lineSeparator, .paragraphSeparator:
      return "\n"
    default:
      return scalar
    }
  }
}

extension HarnessTextSanitizer {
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
        return TextSanitizer.skipEscapeSequence(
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
