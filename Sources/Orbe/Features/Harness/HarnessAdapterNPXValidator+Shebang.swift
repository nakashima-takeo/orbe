import Foundation

extension HarnessAdapterNPXValidator {
  private enum EnvOptionAction {
    case skip(Int)
    case splitInline(Int)
    case splitNext
  }

  private enum EnvQuoteState {
    case none
    case single
    case double
  }

  private enum RawOptionResult {
    case advance
    case endOptions
    case resolved(Bool)
  }

  private struct SplitEnvScanner {
    var tokens: [String] = []
    var current: [UInt8] = []
    var inToken = false
    var quote: EnvQuoteState = .none

    mutating func flush() -> Bool {
      guard inToken else { return true }
      guard let text = String(bytes: current, encoding: .utf8) else { return false }
      tokens.append(text)
      current.removeAll(keepingCapacity: true)
      inToken = false
      return true
    }

    mutating func stepUnquoted(raw: ArraySlice<UInt8>, idx: inout Int) -> Bool {
      let byte = raw[idx]
      if byte == 0x20 || byte == 0x09 {
        idx += 1
        return flush()
      }
      if !inToken, byte == 0x23 {
        idx = raw.endIndex
        return true
      }
      if byte == 0x27 || byte == 0x22 {
        quote = byte == 0x27 ? .single : .double
        inToken = true
        idx += 1
        return true
      }
      if byte == 0x5C {
        inToken = true
        return appendUnescaped(from: raw, at: &idx, escapable: unquotedEscapable)
      }
      current.append(byte)
      inToken = true
      idx += 1
      return true
    }

    mutating func stepSingleQuoted(raw: ArraySlice<UInt8>, idx: inout Int) {
      let byte = raw[idx]
      if byte == 0x27 {
        quote = .none
        idx += 1
      } else if byte == 0x5C, idx + 1 < raw.endIndex,
        raw[idx + 1] == 0x27 || raw[idx + 1] == 0x5C
      {
        current.append(raw[idx + 1])
        idx += 2
      } else {
        current.append(byte)
        idx += 1
      }
    }

    mutating func stepDoubleQuoted(raw: ArraySlice<UInt8>, idx: inout Int) -> Bool {
      let byte = raw[idx]
      if byte == 0x22 {
        quote = .none
        idx += 1
        return true
      }
      if byte == 0x5C {
        return appendUnescaped(from: raw, at: &idx, escapable: doubleQuoteEscapable)
      }
      current.append(byte)
      idx += 1
      return true
    }

    private mutating func appendUnescaped(
      from raw: ArraySlice<UInt8>, at idx: inout Int, escapable: Set<UInt8>
    ) -> Bool {
      let next = idx + 1
      guard next < raw.endIndex else { return false }
      let escaped = raw[next]
      if !escapable.contains(escaped) { current.append(0x5C) }
      current.append(escaped)
      idx = next + 1
      return true
    }
  }

  private static let envOptionsWithArgument: Set<String> = [
    "-u", "-C", "-P", "--unset", "--chdir",
  ]
  private static let maxNestedSplitDepth = 8
  private static let doubleQuoteEscapable: Set<UInt8> = [0x22, 0x23, 0x24, 0x27, 0x5C]
  private static let unquotedEscapable: Set<UInt8> = [0x20, 0x09, 0x22, 0x23, 0x24, 0x27, 0x5C]

  static func isNodeShebangLine(_ line: String) -> Bool {
    let bytes = Array(line.utf8)
    var cursor = 0
    guard let firstRange = nextASCIIWhitespaceToken(in: bytes, from: &cursor),
      let first = String(bytes: bytes[firstRange], encoding: .utf8)
    else { return false }
    if lastPathSegmentUTF8(first) == "node" { return true }
    guard lastPathSegmentUTF8(first) == "env" else { return false }

    var parsingOptions = true
    while let range = nextASCIIWhitespaceToken(in: bytes, from: &cursor) {
      guard let token = String(bytes: bytes[range], encoding: .utf8) else { return false }
      if parsingOptions, token.utf8.first == 0x2D {
        switch applyRawEnvOption(token, range: range, in: bytes, cursor: &cursor) {
        case .advance: continue
        case .endOptions:
          parsingOptions = false
          continue
        case .resolved(let isNode): return isNode
        }
      }
      if token.utf8.contains(0x3D) {
        parsingOptions = false
        continue
      }
      return lastPathSegmentUTF8(token) == "node"
    }
    return false
  }

  private static func applyRawEnvOption(
    _ token: String,
    range: Range<Int>,
    in bytes: [UInt8],
    cursor: inout Int
  ) -> RawOptionResult {
    if token == "--" { return .endOptions }
    switch parseEnvOption(token) {
    case .skip(let count):
      for _ in 1..<count { _ = nextASCIIWhitespaceToken(in: bytes, from: &cursor) }
      return .advance
    case .splitInline(let offset):
      guard let split = splitEnvString(bytes[(range.lowerBound + offset)...]) else {
        return .resolved(false)
      }
      return .resolved(evaluateSplitEnvTokens(split))
    case .splitNext:
      guard let split = splitEnvString(bytes[range.upperBound...]) else {
        return .resolved(false)
      }
      return .resolved(evaluateSplitEnvTokens(split))
    }
  }

  private static func evaluateSplitEnvTokens(_ initial: [String]) -> Bool {
    var queue = initial
    var index = 0
    var parsingOptions = true
    var splitDepth = 0

    while index < queue.count {
      let token = queue[index]
      if parsingOptions, token.utf8.first == 0x2D {
        if token == "--" {
          parsingOptions = false
          index += 1
          continue
        }
        guard
          let nextIdx = applySplitEnvOption(
            token, queue: &queue, index: index, splitDepth: &splitDepth)
        else { return false }
        index = nextIdx
        continue
      }
      if token.utf8.contains(0x3D) {
        parsingOptions = false
        index += 1
        continue
      }
      return lastPathSegmentUTF8(token) == "node"
    }
    return false
  }

  private static func applySplitEnvOption(
    _ token: String, queue: inout [String], index: Int, splitDepth: inout Int
  ) -> Int? {
    switch parseEnvOption(token) {
    case .skip(let count):
      return index + count
    case .splitInline(let offset):
      guard splitDepth < maxNestedSplitDepth,
        let nested = splitEnvString(Array(token.utf8)[offset...])
      else { return nil }
      splitDepth += 1
      queue.insert(contentsOf: nested, at: index + 1)
      return index + 1
    case .splitNext:
      guard splitDepth < maxNestedSplitDepth, index + 1 < queue.count,
        let nested = splitEnvString(Array(queue[index + 1].utf8)[...])
      else { return nil }
      splitDepth += 1
      queue.insert(contentsOf: nested, at: index + 2)
      return index + 2
    }
  }

  private static func parseEnvOption(_ token: String) -> EnvOptionAction {
    if envOptionsWithArgument.contains(token) { return .skip(2) }
    if token == "-S" || token == "--split-string" { return .splitNext }
    let splitPrefix = "--split-string=".utf8
    if token.utf8.starts(with: splitPrefix) { return .splitInline(splitPrefix.count) }
    if token.utf8.starts(with: "--".utf8) { return .skip(1) }

    let bytes = Array(token.utf8.dropFirst())
    for (pos, byte) in bytes.enumerated() {
      if byte == 0x75 || byte == 0x43 || byte == 0x50 {  // -u, -C, -P
        return .skip(pos == bytes.count - 1 ? 2 : 1)
      }
      if byte == 0x53 {  // -S
        return pos == bytes.count - 1 ? .splitNext : .splitInline(pos + 2)
      }
    }
    return .skip(1)
  }

  private static func splitEnvString(_ raw: ArraySlice<UInt8>) -> [String]? {
    var scanner = SplitEnvScanner()
    var idx = raw.startIndex
    while idx < raw.endIndex {
      switch scanner.quote {
      case .none:
        guard scanner.stepUnquoted(raw: raw, idx: &idx) else { return nil }
      case .single:
        scanner.stepSingleQuoted(raw: raw, idx: &idx)
      case .double:
        guard scanner.stepDoubleQuoted(raw: raw, idx: &idx) else { return nil }
      }
    }
    guard scanner.quote == .none, scanner.flush() else { return nil }
    return scanner.tokens
  }

  private static func nextASCIIWhitespaceToken(
    in bytes: [UInt8], from cursor: inout Int
  ) -> Range<Int>? {
    while cursor < bytes.count, bytes[cursor] == 0x20 || bytes[cursor] == 0x09 { cursor += 1 }
    let start = cursor
    while cursor < bytes.count, bytes[cursor] != 0x20 && bytes[cursor] != 0x09 { cursor += 1 }
    return start < cursor ? start..<cursor : nil
  }

  private static func lastPathSegmentUTF8(_ token: String) -> String {
    let bytes = Array(token.utf8)
    let start = bytes.lastIndex(of: 0x2F).map { $0 + 1 } ?? 0
    return String(bytes: bytes[start...], encoding: .utf8) ?? ""
  }
}
