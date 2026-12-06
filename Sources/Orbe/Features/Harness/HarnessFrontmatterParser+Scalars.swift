import Foundation

extension HarnessFrontmatterParser {
  private static let disallowedPlainStarts: Set<Character> = [
    "&", "*", "!", "{", "[", "@", "`", "%", "?", ",", "}", "]", "|", ">", "\"", "'",
  ]
  private static let nullLiterals: Set<String> = ["null", "Null", "NULL", "~"]
  private static let boolLiterals: Set<String> = [
    "true", "True", "TRUE", "false", "False", "FALSE",
  ]

  static func isBlankOrCommentLine(_ line: String, lineNumber: Int) throws -> Bool {
    let spaces = try countLeadingSpaces(line, lineNumber: lineNumber)
    let tail = line.dropFirst(spaces)
    return tail.isEmpty || tail.first == "#"
  }

  static func countLeadingSpaces(_ line: String, lineNumber: Int) throws -> Int {
    var count = 0
    for scalar in line.unicodeScalars {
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

  static func skipLeadingSpaces(_ slice: Substring, lineNumber: Int) throws -> Substring {
    var index = slice.startIndex
    while index < slice.endIndex {
      let ch = slice[index]
      if ch == " " {
        index = slice.index(after: index)
      } else if ch == "\t" {
        throw ParseFailure(
          diagnostic: .error(.tabIndentation, "タブインデントは使用できません。", line: lineNumber))
      } else {
        break
      }
    }
    return slice[index...]
  }

  static func rejectDisallowedTopLevelStart(_ line: String, lineNumber: Int) throws {
    guard let first = line.first else { return }
    if first == "\t" {
      throw ParseFailure(
        diagnostic: .error(.tabIndentation, "タブインデントは使用できません。", line: lineNumber))
    }
    if first == " " {
      throw ParseFailure(
        diagnostic: .error(
          .invalidIndentation, "予期しないインデントです（ネスト構造や複数行スカラーは未対応です）。", line: lineNumber))
    }
    if first == "%" {
      throw ParseFailure(
        diagnostic: .error(.unsupportedSyntax, "YAML 指令は使用できません。", line: lineNumber))
    }
    if line == "..."
      || (line.hasPrefix("...")
        && (line.dropFirst(3).first == " " || line.dropFirst(3).first == "\t"))
    {
      throw ParseFailure(
        diagnostic: .error(.unsupportedSyntax, "文書終端 `...` は使用できません。", line: lineNumber))
    }
    if first == "?" || first == "\"" || first == "'" || first == "-" || line.hasPrefix("<<") {
      throw ParseFailure(
        diagnostic: .error(.unsupportedSyntax, "未対応のトップレベル構文です。", line: lineNumber))
    }
  }

  static func parseMappingKey(_ line: String, lineNumber: Int) throws -> (String, Substring) {
    var index = line.startIndex
    while index < line.endIndex, line[index] != ":" {
      let ch = line[index]
      guard ch.isASCII, ch.isLetter || ch.isNumber || ch == "_" || ch == "-" else {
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
    if let next = afterColon.first {
      if next == "\t" {
        throw ParseFailure(
          diagnostic: .error(.tabIndentation, "タブインデントは使用できません。", line: lineNumber))
      }
      guard next == " " else {
        throw ParseFailure(
          diagnostic: .error(.invalidSyntax, "`:` の後には空白または改行が必要です。", line: lineNumber))
      }
    }
    return (key, afterColon)
  }

  static func verifyTrailingComment(_ rest: Substring, lineNumber: Int) throws {
    guard !rest.isEmpty else { return }
    var sawSpace = false
    var index = rest.startIndex
    while index < rest.endIndex {
      let ch = rest[index]
      if ch == " " {
        sawSpace = true
        index = rest.index(after: index)
      } else if ch == "\t" {
        throw ParseFailure(
          diagnostic: .error(.tabIndentation, "タブインデントは使用できません。", line: lineNumber))
      } else if ch == "#", sawSpace {
        return
      } else {
        throw ParseFailure(
          diagnostic: .error(.invalidSyntax, "値の後ろに不正な文字があります。", line: lineNumber))
      }
    }
  }

  static func parseSingleLineScalar(_ slice: Substring, lineNumber: Int) throws -> YAMLValue {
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
    let trimmed = trimTrailingASCIISpaces(raw)
    return try validateAndClassifyPlainScalar(trimmed, inFlow: false, lineNumber: lineNumber)
  }

  static func parseFlowSequence(
    _ slice: Substring, key: String, lineNumber: Int
  ) throws -> [String] {
    var cursor = try skipLeadingSpaces(slice.dropFirst(), lineNumber: lineNumber)
    if cursor.first == "]" {
      try verifyTrailingComment(cursor.dropFirst(), lineNumber: lineNumber)
      return []
    }
    var items: [String] = []
    while !cursor.isEmpty {
      let (text, rest) = try parseNextFlowElement(cursor, key: key, lineNumber: lineNumber)
      items.append(text)
      guard items.count <= HarnessFileConfinement.Limits.maxSequenceItems else {
        throw ParseFailure(
          diagnostic: .error(
            .tooManySequenceItems(key: key),
            "配列「\(HarnessCatalogDiagnostic.safeLabel(key))」の要素数が上限（1,024 件）を超えています。",
            line: lineNumber))
      }
      cursor = try skipLeadingSpaces(rest, lineNumber: lineNumber)
      if cursor.first == "," {
        cursor = try skipLeadingSpaces(cursor.dropFirst(), lineNumber: lineNumber)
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
    _ cursor: Substring, key: String, lineNumber: Int
  ) throws -> (String, Substring) {
    guard let first = cursor.first else {
      throw ParseFailure(
        diagnostic: .error(.invalidSyntax, "フロー配列が閉じられていません。", line: lineNumber))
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
    let rest: Substring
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
      itemValue = try validateAndClassifyPlainScalar(parsed.0, inFlow: true, lineNumber: lineNumber)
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
    _ slice: Substring, lineNumber: Int
  ) throws -> (String, Substring) {
    var index = slice.startIndex
    var previousWhitespace = false
    while index < slice.endIndex {
      let ch = slice[index]
      if ch == "," || ch == "]" { break }
      if ch == "[" || ch == "{" || ch == "}" {
        throw ParseFailure(
          diagnostic: .error(.unsupportedSyntax, "フロー配列内に未対応の記号が含まれています。", line: lineNumber))
      }
      if ch == "#", previousWhitespace {
        throw ParseFailure(
          diagnostic: .error(.invalidSyntax, "フロー配列がコメントにより閉じられていません。", line: lineNumber))
      }
      previousWhitespace = (ch == " " || ch == "\t")
      index = slice.index(after: index)
    }
    return (trimTrailingASCIISpaces(slice[..<index]), slice[index...])
  }

  private static func stripInlineComment(from slice: Substring) -> Substring {
    var index = slice.startIndex
    var previousWhitespace = false
    while index < slice.endIndex {
      let ch = slice[index]
      if ch == "#", previousWhitespace { return slice[..<index] }
      previousWhitespace = (ch == " " || ch == "\t")
      index = slice.index(after: index)
    }
    return slice
  }

  private static func trimTrailingASCIISpaces(_ slice: Substring) -> String {
    var end = slice.endIndex
    while end > slice.startIndex {
      let before = slice.index(before: end)
      if slice[before] == " " { end = before } else { break }
    }
    return String(slice[..<end])
  }

  private static func validateAndClassifyPlainScalar(
    _ text: String, inFlow: Bool, lineNumber: Int
  ) throws -> YAMLValue {
    guard let first = text.first else {
      throw ParseFailure(
        diagnostic: .error(.invalidSyntax, "空の平文スカラーは使用できません。", line: lineNumber))
    }
    if disallowedPlainStarts.contains(first) {
      throw ParseFailure(
        diagnostic: .error(.unsupportedSyntax, "平文スカラーの先頭に使用できない記号があります。", line: lineNumber))
    }
    if text == ":" || text == "-" || text.hasPrefix(": ") || text.hasPrefix(":\t")
      || text.hasPrefix("- ") || text.hasPrefix("-\t")
    {
      throw ParseFailure(
        diagnostic: .error(.invalidSyntax, "平文スカラーの先頭構文が不正です。", line: lineNumber))
    }
    if text.contains(": ") || text.contains(":\t") || text.hasSuffix(":") {
      throw ParseFailure(
        diagnostic: .error(.invalidSyntax, "平文スカラー内に `: ` または末尾 `:` は使用できません。", line: lineNumber))
    }
    if inFlow,
      text.contains(where: { $0 == "[" || $0 == "]" || $0 == "{" || $0 == "}" || $0 == "," })
    {
      throw ParseFailure(
        diagnostic: .error(.unsupportedSyntax, "フロー配列内の平文スカラーに未対応の記号があります。", line: lineNumber))
    }
    if HarnessCatalogIdentifier.containsForbiddenScalarCharacter(text) {
      throw ParseFailure(
        diagnostic: .error(.forbiddenCharacter, "禁止された制御文字が含まれています。", line: lineNumber))
    }
    return classifyYAML12Scalar(text)
  }

  static func classifyYAML12Scalar(_ text: String) -> YAMLValue {
    if nullLiterals.contains(text) { return .null }
    if boolLiterals.contains(text) { return .bool }
    if isYAML12Number(text) { return .number }
    return .string(text)
  }

  private static func isYAML12Number(_ text: String) -> Bool {
    if text == ".nan" || text == ".NaN" || text == ".NAN" { return true }
    if text.hasPrefix("0o") {
      let body = text.dropFirst(2)
      return !body.isEmpty && body.allSatisfy { $0.isASCII && $0 >= "0" && $0 <= "7" }
    }
    if text.hasPrefix("0x") {
      let body = text.dropFirst(2)
      return !body.isEmpty && body.unicodeScalars.allSatisfy { hexDigitValue($0) != nil }
    }
    let unsigned = (text.first == "+" || text.first == "-") ? text.dropFirst() : text[...]
    if unsigned == ".inf" || unsigned == ".Inf" || unsigned == ".INF" { return true }
    return isDecimalIntOrFloat(unsigned)
  }

  private static func isDecimalIntOrFloat(_ slice: Substring) -> Bool {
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
    _ slice: Substring, from index: inout Substring.Index
  ) -> Int {
    var count = 0
    while index < slice.endIndex, slice[index].isASCII, slice[index].isNumber {
      count += 1
      index = slice.index(after: index)
    }
    return count
  }
}
