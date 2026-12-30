import Foundation

enum HarnessFrontmatterDocumentParser {
  typealias ScalarSlice = Substring.UnicodeScalarView

  enum ScalarValue: Equatable {
    case string(String)
    case null
    case bool
    case number
    case collection
  }

  struct Document {
    let fields: [String: Field]
    let body: String
  }

  struct Field {
    let value: ScalarValue
    let line: Int
  }

  static let firstFrontmatterLine = 2

  static func parse(data: Data, capturedKeys: Set<String>) throws(HarnessExtensionDiagnostic)
    -> Document
  {
    do {
      let (lines, body) = try extractDocument(data)
      return Document(fields: try scanTopLevel(lines, capturedKeys: capturedKeys), body: body)
    } catch let diagnostic as HarnessExtensionDiagnostic {
      throw diagnostic
    } catch {
      throw .error(.invalidSyntax, "frontmatter の解析に失敗しました。")
    }
  }

  static func failure(
    _ code: HarnessExtensionDiagnosticCode, _ message: String, line: Int? = nil
  ) -> HarnessExtensionDiagnostic {
    .error(code, message, line: line)
  }

  private static func extractDocument(_ data: Data) throws -> ([ScalarSlice], String) {
    guard data.count <= HarnessFileConfinement.Limits.maxMarkdownBytes else {
      throw failure(.fileTooLarge, "ファイルサイズが上限（1 MiB）を超えています。")
    }
    guard let text = String(validating: data, as: UTF8.self) else {
      throw failure(.invalidUTF8, "UTF-8 として解釈できないバイト列が含まれています。")
    }
    let utf8 = text.utf8
    if utf8.starts(with: [0xEF, 0xBB, 0xBF]) {
      throw failure(.bomNotAllowed, "UTF-8 BOM は使用できません。", line: 1)
    }
    var cursor = utf8.startIndex
    guard let opening = try nextLine(utf8, cursor: &cursor, lineNumber: 1),
      utf8[opening].elementsEqual("---".utf8)
    else {
      throw failure(.missingFrontmatter, "先頭行は厳密な `---` で始まる必要があります。", line: 1)
    }
    let contentStart = cursor
    var ranges: [Range<String.Index>] = []
    var lineNumber = firstFrontmatterLine
    while let range = try nextLine(utf8, cursor: &cursor, lineNumber: lineNumber) {
      if utf8[range].elementsEqual("---".utf8) {
        try rejectBodyNul(utf8[cursor...], startLine: lineNumber + 1)
        let body = HarnessInstructionText.normalizeForPrompt(String(text[cursor...]))
        return (ranges.map { text.unicodeScalars[$0] }, body)
      }
      guard
        utf8.distance(from: contentStart, to: range.upperBound)
          <= HarnessFileConfinement.Limits.maxFrontmatterBytes
      else {
        throw failure(
          .frontmatterTooLarge, "frontmatter のサイズが上限（64 KiB）を超えています。", line: lineNumber)
      }
      if utf8[range].contains(0) {
        throw failure(.forbiddenCharacter, "NUL 文字は使用できません。", line: lineNumber)
      }
      ranges.append(range)
      lineNumber += 1
    }
    throw failure(.unterminatedFrontmatter, "frontmatter の終端 `---` がありません。")
  }

  private static func nextLine(
    _ utf8: String.UTF8View, cursor: inout String.Index, lineNumber: Int
  ) throws -> Range<String.Index>? {
    guard cursor < utf8.endIndex else { return nil }
    let start = cursor
    while cursor < utf8.endIndex {
      let byte = utf8[cursor]
      if byte == 0x0A {
        let end = cursor
        cursor = utf8.index(after: cursor)
        return start..<end
      }
      if byte == 0x0D {
        let end = cursor
        let next = utf8.index(after: cursor)
        guard next < utf8.endIndex, utf8[next] == 0x0A else {
          throw failure(.invalidLineEnding, "単独の CR 改行は使用できません。", line: lineNumber)
        }
        cursor = utf8.index(after: next)
        return start..<end
      }
      cursor = utf8.index(after: cursor)
    }
    return start..<cursor
  }

  private static func rejectBodyNul(_ body: Substring.UTF8View, startLine: Int) throws {
    guard let nul = body.firstIndex(of: 0) else { return }
    let line = startLine + body[..<nul].filter { $0 == 0x0A }.count
    throw failure(.forbiddenCharacter, "本文に NUL バイトは使用できません。", line: line)
  }

  private static func scanTopLevel(_ lines: [ScalarSlice], capturedKeys: Set<String>) throws
    -> [String: Field]
  {
    try validateRawLines(lines)
    var fields: [String: Field] = [:]
    var keys: Set<String> = []
    var index = 0
    while index < lines.count {
      let line = lines[index]
      let lineNumber = firstFrontmatterLine + index
      if isBlankOrCommentLine(line) {
        index += 1
        continue
      }
      try rejectNonTopLevelStart(line, lineNumber: lineNumber)
      let (key, afterColon) = try parseKey(line, lineNumber: lineNumber)
      guard keys.insert(key).inserted else {
        let label = HarnessExtensionDiagnostic.safeLabel(key)
        throw failure(.duplicateKey(key), "キー「\(label)」が重複しています。", line: lineNumber)
      }
      guard keys.count <= HarnessFileConfinement.Limits.maxFrontmatterKeys else {
        throw failure(
          .tooManyFrontmatterKeys, "frontmatter のキー数が上限（64 件）を超えています。", line: lineNumber)
      }
      let rest = skipHorizontalSpaces(afterColon)
      guard capturedKeys.contains(key) else {
        index = skipIgnoredValue(rest: rest, lines: lines, from: index + 1)
        continue
      }
      let (value, next) = try parseFieldValue(rest: rest, lines: lines, index: index)
      fields[key] = Field(value: value, line: lineNumber)
      index = next
    }
    return fields
  }

  private static func validateRawLines(_ lines: [ScalarSlice]) throws {
    for (offset, line) in lines.enumerated() {
      let lineNumber = firstFrontmatterLine + offset
      if HarnessIdentifier.containsForbiddenScalarCharacter(line) {
        throw failure(.forbiddenCharacter, "禁止された制御文字が含まれています。", line: lineNumber)
      }
      if line.first == "\t", !isBlankOrCommentLine(line) {
        throw failure(.tabIndentation, "タブインデントは使用できません。", line: lineNumber)
      }
    }
  }

  private static func rejectNonTopLevelStart(_ line: ScalarSlice, lineNumber: Int) throws {
    guard let first = line.first else { return }
    if first == " " {
      throw failure(.invalidIndentation, "予期しないインデントです。", line: lineNumber)
    }
    let isDocumentEnd =
      line.starts(with: "...".unicodeScalars)
      && (line.count == 3 || isHorizontalSpace(line[line.index(line.startIndex, offsetBy: 3)]))
    if first == "%" || isDocumentEnd || "?\"'-[{".unicodeScalars.contains(first)
      || line.starts(with: "<<".unicodeScalars)
    {
      throw failure(.unsupportedSyntax, "未対応のトップレベル構文です。", line: lineNumber)
    }
  }

  private static func parseKey(
    _ line: ScalarSlice, lineNumber: Int
  ) throws -> (String, ScalarSlice) {
    guard let colon = line.firstIndex(of: ":"), colon > line.startIndex,
      line[..<colon].allSatisfy({ $0.value >= 0x21 && $0.value <= 0x7E })
    else {
      throw failure(.invalidSyntax, "マッピング行は `key: value` 形式である必要があります。", line: lineNumber)
    }
    let afterColon = line[line.index(after: colon)...]
    if let next = afterColon.first, !isHorizontalSpace(next) {
      throw failure(.invalidSyntax, "`:` の後には空白または改行が必要です。", line: lineNumber)
    }
    return (String(line[..<colon]), afterColon)
  }

  /// `argument-hint: [issue #1] [b]` のような YAML として不正な値でも文書を無効にしないよう、
  /// 中身を解釈せず、続きの行を行頭の形だけで見分ける。
  private static func skipIgnoredValue(rest: ScalarSlice, lines: [ScalarSlice], from start: Int)
    -> Int
  {
    let allowsSequence = rest.isEmpty || rest.first == "#"
    let allowsClosing = rest.first == "[" || rest.first == "{"
    return lines[start...].firstIndex { line in
      !(isBlankOrCommentLine(line) || line.first == " " || (allowsSequence && isDashLine(line))
        || (allowsClosing && (line.first == "]" || line.first == "}")))
    } ?? lines.endIndex
  }

  private static func skipFlowCollection(
    _ rest: ScalarSlice, lines: [ScalarSlice], from start: Int
  ) throws -> (trailing: ScalarSlice, next: Int) {
    var flow = FlowCollection()
    var index = start
    var line = rest
    while true {
      if let trailing = try flow.consume(line, lineNumber: firstFrontmatterLine + index - 1) {
        return (trailing, index)
      }
      guard index < lines.count else {
        throw failure(
          .invalidSyntax, "フローコレクションが閉じていません。", line: firstFrontmatterLine + start - 1)
      }
      line = lines[index]
      index += 1
    }
  }

  private static func isDashLine(_ line: ScalarSlice) -> Bool {
    guard line.first == "-" else { return false }
    let next = line.dropFirst().first
    return next.map(isHorizontalSpace) ?? true
  }

  private static func startsBlockCollection(_ line: ScalarSlice, lineNumber: Int) -> Bool {
    let content = skipHorizontalSpaces(line)
    if isDashLine(content) { return true }
    if content.first == "\"" || content.first == "'" { return false }
    return line.first == " " && (try? parseKey(content, lineNumber: lineNumber)) != nil
  }

  private static func parseFieldValue(
    rest: ScalarSlice, lines: [ScalarSlice], index: Int
  ) throws -> (ScalarValue, Int) {
    if rest.isEmpty || rest.first == "#" {
      let next = lines[(index + 1)...].firstIndex { !isBlankOrCommentLine($0) } ?? lines.endIndex
      guard next < lines.endIndex else { return (.null, next) }
      if startsBlockCollection(lines[next], lineNumber: firstFrontmatterLine + next) {
        return (.collection, skipIgnoredValue(rest: rest, lines: lines, from: next))
      }
      guard lines[next].first == " " else { return (.null, next) }
      return try parseFlowScalar(skipHorizontalSpaces(lines[next]), lines: lines, index: next)
    }
    if rest.first == "|" || rest.first == ">" {
      let (text, next) = try parseBlockScalar(header: rest, lines: lines, from: index + 1)
      return (.string(text), next)
    }
    if rest.first == "[" || rest.first == "{" {
      let (trailing, next) = try skipFlowCollection(rest, lines: lines, from: index + 1)
      try verifyTrailingComment(trailing, lineNumber: firstFrontmatterLine + next - 1)
      return (.collection, next)
    }
    return try parseFlowScalar(rest, lines: lines, index: index)
  }

  static func validateDescription(
    _ field: Field?, diagnostics: inout [HarnessExtensionDiagnostic]
  ) -> String? {
    guard let field else {
      diagnostics.append(.error(.missingRequiredKey("description"), "必須キー「description」がありません。"))
      return nil
    }
    guard case .string(let raw) = field.value else {
      diagnostics.append(
        .error(
          .typeMismatch(key: "description"), "キー「description」は文字列である必要があります。",
          line: field.line))
      return nil
    }
    guard !HarnessIdentifier.containsForbiddenScalarCharacter(raw) else {
      diagnostics.append(
        .error(.forbiddenCharacter, "キー「description」に禁止された制御文字が含まれています。", line: field.line))
      return nil
    }
    let trimmed = HarnessInstructionText.trimUnicodeWhitespace(raw)
    guard !trimmed.isEmpty else {
      diagnostics.append(
        .error(.emptyValue(key: "description"), "キー「description」は空にできません。", line: field.line))
      return nil
    }
    return trimmed
  }
}

extension HarnessFrontmatterDocumentParser {
  private struct FlowCollection {
    var closing: [UnicodeScalar] = []
    var quote: UnicodeScalar?

    private func canStartQuote(after scalar: UnicodeScalar) -> Bool {
      isHorizontalSpace(scalar) || "[{,:".unicodeScalars.contains(scalar)
    }

    private func isEscape(
      _ scalar: UnicodeScalar, followedBy next: UnicodeScalar, in quote: UnicodeScalar
    ) -> Bool {
      quote == "\"" ? scalar == "\\" : scalar == "'" && next == "'"
    }

    /// 最も外側の括弧が閉じたら、その後ろに残る文字を返す。
    mutating func consume(_ line: ScalarSlice, lineNumber: Int) throws -> ScalarSlice? {
      var index = line.startIndex
      var previous: UnicodeScalar = " "
      while index < line.endIndex {
        let scalar = line[index]
        let next = line.index(after: index)
        index = next
        defer { previous = scalar }
        if let quote {
          if next < line.endIndex, isEscape(scalar, followedBy: line[next], in: quote) {
            index = line.index(after: next)
          } else if scalar == quote {
            self.quote = nil
          }
        } else if scalar == "#", isHorizontalSpace(previous) {
          break
        } else if scalar == "\"" || scalar == "'" {
          if canStartQuote(after: previous) {
            quote = scalar
          }
        } else if scalar == "[" || scalar == "{" {
          closing.append(scalar == "[" ? "]" : "}")
        } else if scalar == "]" || scalar == "}" {
          try close(scalar, lineNumber: lineNumber)
          if closing.isEmpty { return line[next...] }
        }
      }
      return nil
    }

    private mutating func close(_ scalar: UnicodeScalar, lineNumber: Int) throws {
      guard closing.popLast() == scalar else {
        throw failure(.invalidSyntax, "フローコレクションの括弧が一致しません。", line: lineNumber)
      }
    }
  }
}
