import Foundation

extension HarnessFrontmatterDocumentParser {
  private static let disallowedPlainStarts: Set<UnicodeScalar> = [
    "&", "*", "!", "{", "[", "@", "`", "%", "?", ",", "}", "]", "|", ">", "\"", "'",
  ]
  private static let nullLiterals = ["null", "Null", "NULL", "~"]
  private static let trueLiterals = ["true", "True", "TRUE"]
  private static let falseLiterals = ["false", "False", "FALSE"]

  static func isHorizontalSpace(_ scalar: UnicodeScalar) -> Bool {
    scalar == " " || scalar == "\t"
  }

  static func skipHorizontalSpaces(_ slice: ScalarSlice) -> ScalarSlice {
    var index = slice.startIndex
    while index < slice.endIndex, isHorizontalSpace(slice[index]) {
      index = slice.index(after: index)
    }
    return slice[index...]
  }

  static func isBlankOrCommentLine(_ line: ScalarSlice) -> Bool {
    let tail = skipHorizontalSpaces(line)
    return tail.isEmpty || tail.first == "#"
  }

  static func verifyTrailingComment(_ rest: ScalarSlice, lineNumber: Int) throws {
    var sawSpace = false
    for scalar in rest {
      if isHorizontalSpace(scalar) {
        sawSpace = true
      } else if scalar == "#", sawSpace {
        return
      } else {
        throw failure(.invalidSyntax, "値の後ろに不正な文字があります。", line: lineNumber)
      }
    }
  }

  static func parseFlowScalar(
    _ first: ScalarSlice, lines: [ScalarSlice], index: Int
  ) throws -> (ScalarValue, Int) {
    guard let quote = first.first, quote == "\"" || quote == "'" else {
      return try parsePlainScalar(first, lines: lines, index: index)
    }
    let lineNumber = firstFrontmatterLine + index
    var line = first
    var content = String.UnicodeScalarView(first)
    var isClosed = closesQuote(first.dropFirst(), quote: quote)
    var next = index + 1
    while !isClosed {
      guard let continuation = continuation(in: lines, from: next) else { break }
      foldQuotedLine(continuation, after: line, quote: quote, into: &content)
      line = continuation.text
      isClosed = closesQuote(line, quote: quote)
      next = continuation.next
    }
    let slice = Substring(String(content)).unicodeScalars
    let (text, rest) =
      quote == "\""
      ? try parseDoubleQuoted(slice, lineNumber: lineNumber)
      : try parseSingleQuoted(slice, lineNumber: lineNumber)
    try verifyTrailingComment(rest, lineNumber: firstFrontmatterLine + next - 1)
    return (.string(text), next)
  }

  private struct Continuation {
    let text: ScalarSlice
    let blankLines: Int
    let next: Int
  }

  private static func continuation(in lines: [ScalarSlice], from start: Int) -> Continuation? {
    guard
      let index = lines[start...].firstIndex(where: { !skipHorizontalSpaces($0).isEmpty }),
      lines[index].first == " "
    else { return nil }
    return Continuation(
      text: skipHorizontalSpaces(lines[index]), blankLines: index - start, next: index + 1)
  }

  private static func parsePlainScalar(
    _ first: ScalarSlice, lines: [ScalarSlice], index: Int
  ) throws -> (ScalarValue, Int) {
    var line = stripInlineComment(first)
    var content = String.UnicodeScalarView(trimTrailingHorizontalSpaces(line))
    var hasComment = line.endIndex < first.endIndex
    var next = index + 1
    while !hasComment, let continuation = continuation(in: lines, from: next),
      continuation.text.first != "#"
    {
      line = stripInlineComment(continuation.text)
      hasComment = line.endIndex < continuation.text.endIndex
      content.append(contentsOf: foldedBreak(continuation.blankLines))
      content.append(contentsOf: trimTrailingHorizontalSpaces(line))
      next = continuation.next
    }
    let slice = Substring(String(content)).unicodeScalars
    return (try classifyPlainScalar(slice, lineNumber: firstFrontmatterLine + index), next)
  }

  private static func foldedBreak(_ blankLines: Int) -> String.UnicodeScalarView {
    (blankLines == 0 ? " " : String(repeating: "\n", count: blankLines)).unicodeScalars
  }

  private static func foldQuotedLine(
    _ continuation: Continuation, after line: ScalarSlice, quote: UnicodeScalar,
    into content: inout String.UnicodeScalarView
  ) {
    var trimmed: UnicodeScalar?
    while let last = content.last, isHorizontalSpace(last) {
      trimmed = last
      content.removeLast()
    }
    let backslashes =
      quote == "\""
      ? trimTrailingHorizontalSpaces(line).reversed().prefix { $0 == "\\" }.count : 0
    let escapesLast = !backslashes.isMultiple(of: 2)
    if escapesLast, let trimmed {
      content.append(trimmed)
    } else if escapesLast {
      content.removeLast()
      content.append(
        contentsOf: String(repeating: "\n", count: continuation.blankLines).unicodeScalars)
      content.append(contentsOf: continuation.text)
      return
    }
    content.append(contentsOf: foldedBreak(continuation.blankLines))
    content.append(contentsOf: continuation.text)
  }

  private static func closesQuote(_ line: ScalarSlice, quote: UnicodeScalar) -> Bool {
    var index = line.startIndex
    while index < line.endIndex {
      let scalar = line[index]
      let next = line.index(after: index)
      if quote == "\"", scalar == "\\", next < line.endIndex {
        index = line.index(after: next)
      } else if scalar == quote {
        guard quote == "'", next < line.endIndex, line[next] == "'" else { return true }
        index = line.index(after: next)
      } else {
        index = next
      }
    }
    return false
  }

  private static func stripInlineComment(_ slice: ScalarSlice) -> ScalarSlice {
    var index = slice.startIndex
    var previousWhitespace = false
    while index < slice.endIndex {
      let scalar = slice[index]
      if scalar == "#", previousWhitespace { return slice[..<index] }
      previousWhitespace = isHorizontalSpace(scalar)
      index = slice.index(after: index)
    }
    return slice
  }

  private static func trimTrailingHorizontalSpaces(_ slice: ScalarSlice) -> ScalarSlice {
    var end = slice.endIndex
    while end > slice.startIndex {
      let before = slice.index(before: end)
      guard isHorizontalSpace(slice[before]) else { break }
      end = before
    }
    return slice[..<end]
  }

  private static func classifyPlainScalar(
    _ slice: ScalarSlice, lineNumber: Int
  ) throws -> ScalarValue {
    guard let first = slice.first else {
      throw failure(.invalidSyntax, "空の平文スカラーは使用できません。", line: lineNumber)
    }
    if disallowedPlainStarts.contains(first) {
      throw failure(.unsupportedSyntax, "平文スカラーの先頭に使用できない記号があります。", line: lineNumber)
    }
    let second = slice.dropFirst().first
    if first == ":" || first == "-", second.map(isHorizontalSpace) ?? true {
      throw failure(.invalidSyntax, "平文スカラーの先頭構文が不正です。", line: lineNumber)
    }
    if nullLiterals.contains(where: { slice.elementsEqual($0.unicodeScalars) }) { return .null }
    if trueLiterals.contains(where: { slice.elementsEqual($0.unicodeScalars) }) {
      return .bool(true)
    }
    if falseLiterals.contains(where: { slice.elementsEqual($0.unicodeScalars) }) {
      return .bool(false)
    }
    if isNumber(slice) { return .number }
    return .string(String(slice))
  }

  private static func isNumber(_ slice: ScalarSlice) -> Bool {
    if [".nan", ".NaN", ".NAN"].contains(where: { slice.elementsEqual($0.unicodeScalars) }) {
      return true
    }
    if slice.starts(with: "0o".unicodeScalars) {
      let body = slice.dropFirst(2)
      return !body.isEmpty && body.allSatisfy { $0.value >= 0x30 && $0.value <= 0x37 }
    }
    if slice.starts(with: "0x".unicodeScalars) {
      let body = slice.dropFirst(2)
      return !body.isEmpty && body.allSatisfy { hexDigitValue($0) != nil }
    }
    let unsigned = (slice.first == "+" || slice.first == "-") ? slice.dropFirst() : slice
    if [".inf", ".Inf", ".INF"].contains(where: { unsigned.elementsEqual($0.unicodeScalars) }) {
      return true
    }
    return isDecimal(unsigned)
  }

  private static func isDecimal(_ slice: ScalarSlice) -> Bool {
    var index = slice.startIndex
    let intDigits = consumeDigits(slice, from: &index)
    var fracDigits = 0
    if index < slice.endIndex, slice[index] == "." {
      index = slice.index(after: index)
      fracDigits = consumeDigits(slice, from: &index)
    }
    guard intDigits > 0 || fracDigits > 0 else { return false }
    if index == slice.endIndex { return true }
    guard slice[index] == "e" || slice[index] == "E" else { return false }
    index = slice.index(after: index)
    if index < slice.endIndex, slice[index] == "+" || slice[index] == "-" {
      index = slice.index(after: index)
    }
    return consumeDigits(slice, from: &index) > 0 && index == slice.endIndex
  }

  private static func consumeDigits(_ slice: ScalarSlice, from index: inout ScalarSlice.Index)
    -> Int
  {
    var count = 0
    while index < slice.endIndex, slice[index].value >= 0x30, slice[index].value <= 0x39 {
      count += 1
      index = slice.index(after: index)
    }
    return count
  }

  private static func parseSingleQuoted(
    _ slice: ScalarSlice, lineNumber: Int
  ) throws -> (String, ScalarSlice) {
    var index = slice.index(after: slice.startIndex)
    var output = String.UnicodeScalarView()
    while index < slice.endIndex {
      let scalar = slice[index]
      let next = slice.index(after: index)
      if scalar == "'" {
        guard next < slice.endIndex, slice[next] == "'" else {
          return (String(output), slice[next...])
        }
        output.append("'")
        index = slice.index(after: next)
        continue
      }
      output.append(scalar)
      index = next
    }
    throw failure(.invalidSyntax, "単一引用符の文字列が閉じられていません。", line: lineNumber)
  }

  private static func parseDoubleQuoted(
    _ slice: ScalarSlice, lineNumber: Int
  ) throws -> (String, ScalarSlice) {
    var index = slice.index(after: slice.startIndex)
    var output = String.UnicodeScalarView()
    while index < slice.endIndex {
      let scalar = slice[index]
      if scalar == "\"" {
        let text = String(output)
        if HarnessIdentifier.containsForbiddenScalarCharacter(text) {
          throw failure(.forbiddenCharacter, "禁止された制御文字が含まれています。", line: lineNumber)
        }
        return (text, slice[slice.index(after: index)...])
      }
      if scalar == "\\" {
        let (decoded, after) = try decodeEscape(slice, backslash: index, lineNumber: lineNumber)
        output.append(decoded)
        index = after
        continue
      }
      output.append(scalar)
      index = slice.index(after: index)
    }
    throw failure(.invalidSyntax, "二重引用符の文字列が閉じられていません。", line: lineNumber)
  }

  private static func decodeEscape(
    _ slice: ScalarSlice, backslash: ScalarSlice.Index, lineNumber: Int
  ) throws -> (UnicodeScalar, ScalarSlice.Index) {
    let codeIndex = slice.index(after: backslash)
    guard codeIndex < slice.endIndex else {
      throw failure(.invalidEscape, "エスケープシーケンスが途中で終了しています。", line: lineNumber)
    }
    let next = slice.index(after: codeIndex)
    let code = slice[codeIndex]
    if let simple = simpleEscape(code) { return (simple, next) }
    let digits: Int
    switch code {
    case "x": digits = 2
    case "u": digits = 4
    case "U": digits = 8
    default: throw failure(.invalidEscape, "未知のエスケープシーケンスです。", line: lineNumber)
    }
    var cursor = next
    var value: UInt32 = 0
    for _ in 0..<digits {
      guard cursor < slice.endIndex, let digit = hexDigitValue(slice[cursor]) else {
        throw failure(.invalidEscape, "16 進エスケープの形式が不正です。", line: lineNumber)
      }
      value = (value << 4) | digit
      cursor = slice.index(after: cursor)
    }
    guard let scalar = UnicodeScalar(value) else {
      throw failure(.invalidEscape, "不正な Unicode スカラー値（孤立サロゲート等）です。", line: lineNumber)
    }
    return (scalar, cursor)
  }

  private static func simpleEscape(_ code: UnicodeScalar) -> UnicodeScalar? {
    switch code {
    case "\\": "\\"
    case "\"": "\""
    case "/": "/"
    case "0": UnicodeScalar(0x00)
    case "a": UnicodeScalar(0x07)
    case "b": UnicodeScalar(0x08)
    case "t": UnicodeScalar(0x09)
    case "n": UnicodeScalar(0x0A)
    case "v": UnicodeScalar(0x0B)
    case "f": UnicodeScalar(0x0C)
    case "r": UnicodeScalar(0x0D)
    case "e": UnicodeScalar(0x1B)
    case " ": UnicodeScalar(0x20)
    case "N": UnicodeScalar(0x85)
    case "_": UnicodeScalar(0xA0)
    case "L": UnicodeScalar(0x2028)
    case "P": UnicodeScalar(0x2029)
    default: nil
    }
  }

  private static func hexDigitValue(_ scalar: UnicodeScalar) -> UInt32? {
    switch scalar.value {
    case 0x30...0x39: scalar.value - 0x30
    case 0x41...0x46: scalar.value - 0x41 + 10
    case 0x61...0x66: scalar.value - 0x61 + 10
    default: nil
    }
  }
}
