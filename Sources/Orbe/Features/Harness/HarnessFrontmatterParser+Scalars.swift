import Foundation

extension HarnessFrontmatterParser {
  private static let disallowedPlainStarts: Set<UnicodeScalar> = [
    "&", "*", "!", "{", "[", "@", "`", "%", "?", ",", "}", "]", "|", ">", "\"", "'",
  ]
  private static let nullLiterals = ["null", "Null", "NULL", "~"]
  private static let boolLiterals = ["true", "True", "TRUE", "false", "False", "FALSE"]

  static func isHorizontalSpace(_ scalar: UnicodeScalar) -> Bool {
    scalar == " " || scalar == "\t"
  }

  static func isBlankOrCommentLine(_ line: ScalarSlice) -> Bool {
    let tail = skipHorizontalSpaces(line)
    return tail.isEmpty || tail.first == "#"
  }

  static func countLeadingSpaces(_ line: ScalarSlice, lineNumber: Int) throws -> Int {
    var count = 0
    for scalar in line {
      if scalar == " " {
        count += 1
      } else if scalar == "\t" {
        throw ParseFailure(
          diagnostic: .error(.tabIndentation, "タブインデントは使用できません。", line: lineNumber))
      } else {
        break
      }
    }
    return count
  }

  static func skipHorizontalSpaces(_ slice: ScalarSlice) -> ScalarSlice {
    var index = slice.startIndex
    while index < slice.endIndex, isHorizontalSpace(slice[index]) {
      index = slice.index(after: index)
    }
    return slice[index...]
  }

  static func rejectDisallowedTopLevelStart(_ line: ScalarSlice, lineNumber: Int) throws {
    guard let first = line.first else { return }
    let spaces = try countLeadingSpaces(line, lineNumber: lineNumber)
    if spaces > 0 {
      throw ParseFailure(
        diagnostic: .error(
          .invalidIndentation, "予期しないインデントです（ネスト構造や複数行スカラーは未対応です）。", line: lineNumber))
    }
    if first == "%" {
      throw ParseFailure(
        diagnostic: .error(.unsupportedSyntax, "YAML 指令は使用できません。", line: lineNumber))
    }
    if startsWithScalars(line, "...") {
      let rest = line.dropFirst(3)
      if rest.isEmpty || rest.first.map(isHorizontalSpace) == true {
        throw ParseFailure(
          diagnostic: .error(.unsupportedSyntax, "文書終端 `...` は使用できません。", line: lineNumber))
      }
    }
    if first == "?" || first == "\"" || first == "'" || first == "-"
      || startsWithScalars(line, "<<")
    {
      throw ParseFailure(
        diagnostic: .error(.unsupportedSyntax, "未対応のトップレベル構文です。", line: lineNumber))
    }
  }

  static func parseMappingKey(_ line: ScalarSlice, lineNumber: Int) throws -> (String, ScalarSlice)
  {
    var index = line.startIndex
    while index < line.endIndex, line[index] != ":" {
      guard isASCIIKeyScalar(line[index]) else {
        throw ParseFailure(
          diagnostic: .error(.invalidSyntax, "キー名に使用できない文字が含まれています。", line: lineNumber))
      }
      index = line.index(after: index)
    }
    guard index > line.startIndex, index < line.endIndex, line[index] == ":" else {
      throw ParseFailure(
        diagnostic: .error(.invalidSyntax, "マッピング行は `key: value` 形式である必要があります。", line: lineNumber))
    }
    let key = String(line[..<index])
    let afterColon = line[line.index(after: index)...]
    if let next = afterColon.first, !isHorizontalSpace(next) {
      throw ParseFailure(
        diagnostic: .error(.invalidSyntax, "`:` の後には空白または改行が必要です。", line: lineNumber))
    }
    return (key, afterColon)
  }

  static func verifyTrailingComment(_ rest: ScalarSlice, lineNumber: Int) throws {
    guard !rest.isEmpty else { return }
    var sawSpace = false
    for scalar in rest {
      if isHorizontalSpace(scalar) {
        sawSpace = true
      } else if scalar == "#", sawSpace {
        return
      } else {
        throw ParseFailure(
          diagnostic: .error(.invalidSyntax, "値の後ろに不正な文字があります。", line: lineNumber))
      }
    }
  }

  static func parseSingleLineScalar(_ slice: ScalarSlice, lineNumber: Int) throws -> YAMLValue {
    if slice.first == "\"" {
      let (text, rest) = try parseDoubleQuotedScalar(slice, lineNumber: lineNumber)
      try verifyTrailingComment(rest, lineNumber: lineNumber)
      return .string(text)
    }
    if slice.first == "'" {
      let (text, rest) = try parseSingleQuotedScalar(slice, lineNumber: lineNumber)
      try verifyTrailingComment(rest, lineNumber: lineNumber)
      return .string(text)
    }
    let raw = stripInlineComment(from: slice)
    let trimmed = trimTrailingHorizontalSpaces(raw)
    return try validateAndClassifyPlainScalar(trimmed, lineNumber: lineNumber)
  }

  static func parseFlowSequence(
    _ slice: ScalarSlice, key: String, lineNumber: Int
  ) throws -> [String] {
    let afterOpen = slice.dropFirst()
    var cursor = skipHorizontalSpaces(afterOpen)
    var precededByWhitespace = cursor.startIndex != afterOpen.startIndex
    if cursor.first == "]" {
      try verifyTrailingComment(cursor.dropFirst(), lineNumber: lineNumber)
      return []
    }
    var items: [String] = []
    while !cursor.isEmpty {
      let (text, rest) = try parseNextFlowElement(
        cursor, precededByWhitespace: precededByWhitespace, key: key, lineNumber: lineNumber)
      items.append(text)
      guard items.count <= HarnessFileConfinement.Limits.maxSequenceItems else {
        throw ParseFailure(
          diagnostic: .error(
            .tooManySequenceItems(key: key),
            "配列「\(HarnessCatalogDiagnostic.safeLabel(key))」の要素数が上限（1,024 件）を超えています。",
            line: lineNumber))
      }
      cursor = skipHorizontalSpaces(rest)
      if cursor.first == "," {
        let afterComma = cursor.dropFirst()
        cursor = skipHorizontalSpaces(afterComma)
        precededByWhitespace = cursor.startIndex != afterComma.startIndex
        if cursor.isEmpty { break }
        continue
      }
      if cursor.first == "]" {
        try verifyTrailingComment(cursor.dropFirst(), lineNumber: lineNumber)
        return items
      }
      throw ParseFailure(
        diagnostic: .error(.invalidSyntax, "フロー配列の要素区切りが不正です。", line: lineNumber))
    }
    throw ParseFailure(
      diagnostic: .error(.invalidSyntax, "フロー配列が閉じられていません。", line: lineNumber))
  }

  private static func parseNextFlowElement(
    _ cursor: ScalarSlice, precededByWhitespace: Bool, key: String, lineNumber: Int
  ) throws -> (String, ScalarSlice) {
    guard let first = cursor.first else {
      throw ParseFailure(
        diagnostic: .error(.invalidSyntax, "フロー配列が閉じられていません。", line: lineNumber))
    }
    if first == "#" {
      let message =
        precededByWhitespace
        ? "フロー配列内に未終端のコメントがあります。"
        : "フロー配列の平文要素は '#' で始められません。"
      throw ParseFailure(diagnostic: .error(.invalidSyntax, message, line: lineNumber))
    }
    if first == "," || first == "]" {
      throw ParseFailure(
        diagnostic: .error(.invalidSyntax, "フロー配列に空要素または末尾カンマは指定できません。", line: lineNumber))
    }
    if first == "[" || first == "{" {
      throw ParseFailure(
        diagnostic: .error(.unsupportedSyntax, "入れ子になったフロー構造は使用できません。", line: lineNumber))
    }
    let itemValue: YAMLValue
    let rest: ScalarSlice
    if first == "\"" {
      let parsed = try parseDoubleQuotedScalar(cursor, lineNumber: lineNumber)
      itemValue = .string(parsed.0)
      rest = parsed.1
    } else if first == "'" {
      let parsed = try parseSingleQuotedScalar(cursor, lineNumber: lineNumber)
      itemValue = .string(parsed.0)
      rest = parsed.1
    } else {
      let parsed = try readFlowPlainElement(cursor, lineNumber: lineNumber)
      itemValue = try validateAndClassifyPlainScalar(parsed.0, lineNumber: lineNumber)
      rest = parsed.1
    }
    guard case .string(let text) = itemValue else {
      throw ParseFailure(
        diagnostic: .error(
          .typeMismatch(key: key),
          "配列「\(HarnessCatalogDiagnostic.safeLabel(key))」の要素は文字列である必要があります。",
          line: lineNumber))
    }
    return (text, rest)
  }

  private static func readFlowPlainElement(
    _ slice: ScalarSlice, lineNumber: Int
  ) throws -> (ScalarSlice, ScalarSlice) {
    var index = slice.startIndex
    var previousWhitespace = false
    while index < slice.endIndex {
      let scalar = slice[index]
      if scalar == "," || scalar == "]" { break }
      if scalar == "[" || scalar == "{" || scalar == "}" {
        throw ParseFailure(
          diagnostic: .error(.unsupportedSyntax, "フロー配列内に未対応の記号が含まれています。", line: lineNumber))
      }
      if scalar == "#", previousWhitespace {
        throw ParseFailure(
          diagnostic: .error(.invalidSyntax, "フロー配列がコメントにより閉じられていません。", line: lineNumber))
      }
      previousWhitespace = isHorizontalSpace(scalar)
      index = slice.index(after: index)
    }
    return (trimTrailingHorizontalSpaces(slice[..<index]), slice[index...])
  }

  private static func stripInlineComment(from slice: ScalarSlice) -> ScalarSlice {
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
      if isHorizontalSpace(slice[before]) { end = before } else { break }
    }
    return slice[..<end]
  }

  private static func validateAndClassifyPlainScalar(
    _ slice: ScalarSlice, lineNumber: Int
  ) throws -> YAMLValue {
    guard let first = slice.first else {
      throw ParseFailure(
        diagnostic: .error(.invalidSyntax, "空の平文スカラーは使用できません。", line: lineNumber))
    }
    if disallowedPlainStarts.contains(first) {
      throw ParseFailure(
        diagnostic: .error(.unsupportedSyntax, "平文スカラーの先頭に使用できない記号があります。", line: lineNumber))
    }
    if hasDisallowedPlainPrefix(slice) {
      throw ParseFailure(
        diagnostic: .error(.invalidSyntax, "平文スカラーの先頭構文が不正です。", line: lineNumber))
    }
    if slice.last == ":" || containsColonFollowedByHorizontalSpace(slice) {
      throw ParseFailure(
        diagnostic: .error(.invalidSyntax, "平文スカラー内に `: ` または末尾 `:` は使用できません。", line: lineNumber))
    }
    return classifyYAML12Scalar(slice)
  }

  private static func hasDisallowedPlainPrefix(_ slice: ScalarSlice) -> Bool {
    guard let first = slice.first, first == ":" || first == "-" else { return false }
    let after = slice.index(after: slice.startIndex)
    return after == slice.endIndex || isHorizontalSpace(slice[after])
  }

  private static func containsColonFollowedByHorizontalSpace(_ slice: ScalarSlice) -> Bool {
    var index = slice.startIndex
    while index < slice.endIndex {
      let next = slice.index(after: index)
      if slice[index] == ":", next < slice.endIndex, isHorizontalSpace(slice[next]) {
        return true
      }
      index = next
    }
    return false
  }

  private static func classifyYAML12Scalar(_ slice: ScalarSlice) -> YAMLValue {
    if nullLiterals.contains(where: { slice.elementsEqual($0.unicodeScalars) }) { return .null }
    if boolLiterals.contains(where: { slice.elementsEqual($0.unicodeScalars) }) { return .bool }
    if isYAML12Number(slice) { return .number }
    return .string(String(slice))
  }

  private static func isYAML12Number(_ slice: ScalarSlice) -> Bool {
    if slice.elementsEqual(".nan".unicodeScalars) || slice.elementsEqual(".NaN".unicodeScalars)
      || slice.elementsEqual(".NAN".unicodeScalars)
    {
      return true
    }
    if startsWithScalars(slice, "0o") {
      let body = slice.dropFirst(2)
      return !body.isEmpty && body.allSatisfy { $0.value >= 0x30 && $0.value <= 0x37 }
    }
    if startsWithScalars(slice, "0x") {
      let body = slice.dropFirst(2)
      return !body.isEmpty && body.allSatisfy { hexDigitValue($0) != nil }
    }
    let unsigned = (slice.first == "+" || slice.first == "-") ? slice.dropFirst() : slice
    if unsigned.elementsEqual(".inf".unicodeScalars)
      || unsigned.elementsEqual(".Inf".unicodeScalars)
      || unsigned.elementsEqual(".INF".unicodeScalars)
    {
      return true
    }
    return isDecimalIntOrFloat(unsigned)
  }

  private static func isDecimalIntOrFloat(_ slice: ScalarSlice) -> Bool {
    guard !slice.isEmpty else { return false }
    var index = slice.startIndex
    let intDigits = consumeASCIIDigits(slice, from: &index)
    var fracDigits = 0
    var hasDot = false
    if index < slice.endIndex, slice[index] == "." {
      hasDot = true
      index = slice.index(after: index)
      fracDigits = consumeASCIIDigits(slice, from: &index)
    }
    guard intDigits > 0 || (hasDot && fracDigits > 0) else { return false }
    if index == slice.endIndex { return true }
    guard slice[index] == "e" || slice[index] == "E" else { return false }
    index = slice.index(after: index)
    if index < slice.endIndex, slice[index] == "+" || slice[index] == "-" {
      index = slice.index(after: index)
    }
    return consumeASCIIDigits(slice, from: &index) > 0 && index == slice.endIndex
  }

  private static func consumeASCIIDigits(
    _ slice: ScalarSlice, from index: inout ScalarSlice.Index
  ) -> Int {
    var count = 0
    while index < slice.endIndex, slice[index].value >= 0x30, slice[index].value <= 0x39 {
      count += 1
      index = slice.index(after: index)
    }
    return count
  }

  private static func startsWithScalars(_ slice: ScalarSlice, _ prefix: String) -> Bool {
    slice.starts(with: prefix.unicodeScalars)
  }

  private static func isASCIIKeyScalar(_ scalar: UnicodeScalar) -> Bool {
    let value = scalar.value
    return (value >= 0x61 && value <= 0x7A)
      || (value >= 0x41 && value <= 0x5A)
      || (value >= 0x30 && value <= 0x39)
      || value == 0x5F || value == 0x2D
  }
}
