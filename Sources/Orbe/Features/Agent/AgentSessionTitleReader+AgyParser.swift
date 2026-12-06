import Foundation

extension AgentSessionTitleReader {
  /// `agy` の `annotations/<id>.pbtxt` からトップレベルの最終 `title` 文字列を復元する。
  static func parseAgyAnnotation(_ data: Data) -> SessionTitleLookup {
    var parser = AgyAnnotationParser(Array(data))
    return parser.parse()
  }
}

/// protobuf text format のトップレベル `title` 文字列リテラルをバイト列から復元する純パーサ。
private struct AgyAnnotationParser {
  private let bytes: [UInt8]
  private var index = 0

  init(_ bytes: [UInt8]) {
    self.bytes = bytes
  }

  mutating func parse() -> SessionTitleLookup {
    var lastTitle: String?
    while true {
      skipTrivia(includingSeparators: true)
      if index >= bytes.count { break }
      guard consumeTopLevelField(into: &lastTitle) else { return .unavailable }
    }
    guard let lastTitle else { return .absent }
    let cleaned = TabTitle.sanitize(lastTitle)
    return cleaned.isEmpty ? .absent : .found(cleaned)
  }

  private mutating func consumeTopLevelField(into lastTitle: inout String?) -> Bool {
    guard let fieldName = readFieldName() else { return false }
    skipTrivia(includingSeparators: false)
    guard index < bytes.count else { return false }
    let next = bytes[index]
    if next == 0x3A {
      index += 1
      skipTrivia(includingSeparators: false)
      guard index < bytes.count else { return false }
      if fieldName == "title", isQuote(bytes[index]) {
        guard let decoded = readAdjacentStrings() else { return false }
        lastTitle = decoded
        return true
      }
      return skipValue()
    }
    if next == 0x7B || next == 0x3C {
      return skipBalancedGroup(open: next)
    }
    return false
  }

  private mutating func skipTrivia(includingSeparators: Bool) {
    while index < bytes.count {
      let b = bytes[index]
      if isWhitespace(b) || (includingSeparators && (b == 0x2C || b == 0x3B)) {
        index += 1
      } else if b == 0x23 {
        index += 1
        while index < bytes.count, bytes[index] != 0x0A { index += 1 }
      } else {
        return
      }
    }
  }

  private mutating func readFieldName() -> String? {
    let start = index
    let first = bytes[index]
    if first == 0x5B {
      index += 1
      while index < bytes.count, bytes[index] != 0x5D {
        if bytes[index] == 0x0A || bytes[index] == 0x0D { return nil }
        index += 1
      }
      guard index < bytes.count else { return nil }
      index += 1
      return String(bytes: bytes[start..<index], encoding: .utf8)
    }
    guard isIdentChar(first) else { return nil }
    while index < bytes.count, isIdentChar(bytes[index]) { index += 1 }
    return String(bytes: bytes[start..<index], encoding: .utf8)
  }

  private mutating func skipValue() -> Bool {
    let b = bytes[index]
    if isQuote(b) { return skipAdjacentStrings() }
    if b == 0x7B || b == 0x3C || b == 0x5B { return skipBalancedGroup(open: b) }
    guard isScalarChar(b) else { return false }
    while index < bytes.count, isScalarChar(bytes[index]) { index += 1 }
    return true
  }

  private mutating func skipBalancedGroup(open: UInt8) -> Bool {
    guard let close = closingDelimiter(for: open) else { return false }
    var stack: [UInt8] = [close]
    index += 1
    while index < bytes.count, !stack.isEmpty {
      skipTrivia(includingSeparators: false)
      guard index < bytes.count else { return false }
      let b = bytes[index]
      if isQuote(b) {
        guard readStringBytes() != nil else { return false }
      } else if let expected = closingDelimiter(for: b) {
        stack.append(expected)
        index += 1
      } else if b == 0x7D || b == 0x3E || b == 0x5D {
        guard stack.popLast() == b else { return false }
        index += 1
      } else {
        index += 1
      }
    }
    return stack.isEmpty
  }

  /// `title` 以外の文字列・`bytes` リテラルは構文とエスケープだけを検証し、非 UTF-8 バイト列を許容する。
  private mutating func skipAdjacentStrings() -> Bool {
    while index < bytes.count, isQuote(bytes[index]) {
      guard readStringBytes() != nil else { return false }
      skipTrivia(includingSeparators: false)
    }
    return true
  }

  private mutating func readAdjacentStrings() -> String? {
    var combined: [UInt8] = []
    while index < bytes.count, isQuote(bytes[index]) {
      guard let part = readStringBytes() else { return nil }
      combined.append(contentsOf: part)
      skipTrivia(includingSeparators: false)
    }
    return String(bytes: combined, encoding: .utf8)
  }

  private mutating func readStringBytes() -> [UInt8]? {
    let quote = bytes[index]
    index += 1
    var out: [UInt8] = []
    while index < bytes.count {
      let b = bytes[index]
      index += 1
      if b == quote { return out }
      if b == 0x0A || b == 0x0D { return nil }
      if b == 0x5C {
        guard appendEscape(into: &out) else { return nil }
      } else {
        out.append(b)
      }
    }
    return nil
  }

  private mutating func appendEscape(into out: inout [UInt8]) -> Bool {
    guard index < bytes.count else { return false }
    let esc = bytes[index]
    index += 1
    switch esc {
    case 0x22: out.append(0x22)
    case 0x27: out.append(0x27)
    case 0x5C: out.append(0x5C)
    case 0x3F: out.append(0x3F)
    case 0x6E: out.append(0x0A)
    case 0x72: out.append(0x0D)
    case 0x74: out.append(0x09)
    case 0x61: out.append(0x07)
    case 0x62: out.append(0x08)
    case 0x66: out.append(0x0C)
    case 0x76: out.append(0x0B)
    case 0x30...0x37: return appendOctalEscape(firstDigit: esc, into: &out)
    case 0x78, 0x58: return appendHexByteEscape(into: &out)
    case 0x75: return appendUnicodeEscape16(into: &out)
    case 0x55: return appendUnicodeEscape32(into: &out)
    default: return false
    }
    return true
  }

  private mutating func appendOctalEscape(firstDigit: UInt8, into out: inout [UInt8]) -> Bool {
    var value = Int(firstDigit - 0x30)
    var count = 1
    while count < 3, index < bytes.count, bytes[index] >= 0x30, bytes[index] <= 0x37 {
      value = value * 8 + Int(bytes[index] - 0x30)
      index += 1
      count += 1
    }
    guard value <= 0xFF else { return false }
    out.append(UInt8(value))
    return true
  }

  private mutating func appendHexByteEscape(into out: inout [UInt8]) -> Bool {
    guard index < bytes.count, let first = hexValue(bytes[index]) else { return false }
    index += 1
    var value = first
    if index < bytes.count, let second = hexValue(bytes[index]) {
      index += 1
      value = value * 16 + second
    }
    out.append(UInt8(value))
    return true
  }

  private mutating func appendUnicodeEscape16(into out: inout [UInt8]) -> Bool {
    guard let code = readFixedHex(digits: 4) else { return false }
    if code >= 0xD800, code <= 0xDBFF {
      guard index + 2 <= bytes.count, bytes[index] == 0x5C, bytes[index + 1] == 0x75 else {
        return false
      }
      index += 2
      guard let low = readFixedHex(digits: 4), low >= 0xDC00, low <= 0xDFFF else { return false }
      let combined = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
      guard let scalar = Unicode.Scalar(combined) else { return false }
      out.append(contentsOf: scalar.utf8)
      return true
    }
    guard let scalar = Unicode.Scalar(code) else { return false }
    out.append(contentsOf: scalar.utf8)
    return true
  }

  private mutating func appendUnicodeEscape32(into out: inout [UInt8]) -> Bool {
    guard let code = readFixedHex(digits: 8), let scalar = Unicode.Scalar(code) else {
      return false
    }
    out.append(contentsOf: scalar.utf8)
    return true
  }

  private mutating func readFixedHex(digits: Int) -> UInt32? {
    guard index + digits <= bytes.count else { return nil }
    var value: UInt32 = 0
    for _ in 0..<digits {
      guard let d = hexValue(bytes[index]) else { return nil }
      value = (value << 4) | UInt32(d)
      index += 1
    }
    return value
  }

  private func hexValue(_ b: UInt8) -> Int? {
    switch b {
    case 0x30...0x39: return Int(b - 0x30)
    case 0x41...0x46: return Int(b - 0x41) + 10
    case 0x61...0x66: return Int(b - 0x61) + 10
    default: return nil
    }
  }

  private func closingDelimiter(for open: UInt8) -> UInt8? {
    switch open {
    case 0x7B: return 0x7D
    case 0x3C: return 0x3E
    case 0x5B: return 0x5D
    default: return nil
    }
  }

  private func isWhitespace(_ b: UInt8) -> Bool {
    b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D || b == 0x0B || b == 0x0C
  }

  private func isQuote(_ b: UInt8) -> Bool { b == 0x22 || b == 0x27 }

  private func isIdentChar(_ b: UInt8) -> Bool {
    (b >= 0x30 && b <= 0x39)
      || (b >= 0x41 && b <= 0x5A)
      || (b >= 0x61 && b <= 0x7A)
      || b == 0x5F
  }

  private func isScalarChar(_ b: UInt8) -> Bool {
    isIdentChar(b) || b == 0x2E || b == 0x2D || b == 0x2B
  }
}
