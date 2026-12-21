import Foundation

/// `SKILL.md` パーサ。frontmatter のトップレベルから `name`・`description` だけを読み、
/// 他ツール向けの任意キー（`license`・入れ子マップの `metadata`・`argument-hint` 等）は値ごと読み飛ばす。
enum HarnessSkillDocumentParser {
  typealias ScalarSlice = Substring.UnicodeScalarView

  struct Outcome: Equatable, Sendable {
    let description: String?
    let body: String?
    let diagnostics: [HarnessExtensionDiagnostic]
  }

  enum ScalarValue: Equatable {
    case string(String)
    case null
    case bool
    case number
  }

  private struct Document {
    let lines: [ScalarSlice]
    let body: String
  }

  private struct Field {
    let value: ScalarValue
    let line: Int
  }

  /// frontmatter の 1 行目（`---` の次の行）の行番号。
  static let firstFrontmatterLine = 2

  static func parse(data: Data, expectedLocalName: String, isPluginScoped: Bool) -> Outcome {
    let document: Document
    let fields: [String: Field]
    do {
      document = try extractDocument(data)
      fields = try scanTopLevel(document.lines)
    } catch let diagnostic as HarnessExtensionDiagnostic {
      return Outcome(description: nil, body: nil, diagnostics: [diagnostic])
    } catch {
      return Outcome(
        description: nil, body: nil,
        diagnostics: [.error(.invalidSyntax, "frontmatter の解析に失敗しました。")])
    }
    var diagnostics: [HarnessExtensionDiagnostic] = []
    validateName(
      fields["name"], expected: expectedLocalName, isPluginScoped: isPluginScoped,
      diagnostics: &diagnostics)
    let description = validateDescription(fields["description"], diagnostics: &diagnostics)
    guard let description, !diagnostics.contains(where: { $0.severity == .error }) else {
      return Outcome(description: nil, body: nil, diagnostics: diagnostics)
    }
    return Outcome(description: description, body: document.body, diagnostics: diagnostics)
  }

  static func failure(
    _ code: HarnessExtensionDiagnosticCode, _ message: String, line: Int? = nil
  ) -> HarnessExtensionDiagnostic {
    .error(code, message, line: line)
  }

  private static func extractDocument(_ data: Data) throws -> Document {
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
        return Document(lines: ranges.map { text.unicodeScalars[$0] }, body: body)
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

  /// 改行（LF・CRLF）を除いた 1 行の範囲を返し、`cursor` を次の行頭へ進める。単独の CR は拒否する。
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

  private static func scanTopLevel(_ lines: [ScalarSlice]) throws -> [String: Field] {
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
      guard key == "name" || key == "description" else {
        index = skipIgnoredValue(rest: rest, lines: lines, from: index + 1)
        continue
      }
      let (value, next) = try parseFieldValue(key: key, rest: rest, lines: lines, index: index)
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

  /// `:` より前の非空の印字可能 ASCII をキーとする（ドットを含む拡張キーも許容する）。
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

  /// 未知キーの値（インデント 1 以上の行、値が空のときはインデント 0 の `- ` 配列行も）を読み飛ばす。
  private static func skipIgnoredValue(rest: ScalarSlice, lines: [ScalarSlice], from start: Int)
    -> Int
  {
    let allowsSequence = rest.isEmpty || rest.first == "#"
    var index = start
    while index < lines.count {
      let line = lines[index]
      if isBlankOrCommentLine(line) || line.first == " " || (allowsSequence && isDashLine(line)) {
        index += 1
        continue
      }
      break
    }
    return index
  }

  private static func isDashLine(_ line: ScalarSlice) -> Bool {
    guard line.first == "-" else { return false }
    let next = line.dropFirst().first
    return next.map(isHorizontalSpace) ?? true
  }

  private static func parseFieldValue(
    key: String, rest: ScalarSlice, lines: [ScalarSlice], index: Int
  ) throws -> (ScalarValue, Int) {
    let lineNumber = firstFrontmatterLine + index
    if rest.isEmpty || rest.first == "#" {
      return (.null, index + 1)
    }
    if rest.first == "|" || rest.first == ">" {
      let (text, next) = try parseBlockScalar(header: rest, lines: lines, from: index + 1)
      return (.string(text), next)
    }
    if rest.first == "[" || rest.first == "{" {
      let label = HarnessExtensionDiagnostic.safeLabel(key)
      throw failure(.typeMismatch(key: key), "キー「\(label)」は文字列である必要があります。", line: lineNumber)
    }
    return (try parseSingleLineScalar(rest, lineNumber: lineNumber), index + 1)
  }

  private static func validateName(
    _ field: Field?, expected: String, isPluginScoped: Bool,
    diagnostics: inout [HarnessExtensionDiagnostic]
  ) {
    guard let field else {
      diagnostics.append(.error(.missingRequiredKey("name"), "必須キー「name」がありません。"))
      return
    }
    guard case .string(let name) = field.value else {
      diagnostics.append(
        .error(.typeMismatch(key: "name"), "キー「name」は文字列である必要があります。", line: field.line))
      return
    }
    let label = HarnessExtensionDiagnostic.safeLabel(name)
    if !isPluginScoped, HarnessIdentifier.isReservedStandaloneSkillName(name) {
      diagnostics.append(
        .error(.reservedSkillName(name), "スキル名「\(label)」は予約されているため使用できません。", line: field.line))
    } else if !HarnessIdentifier.isValidSegment(name) {
      diagnostics.append(
        .error(.invalidSkillName(name), "スキル名「\(label)」が規約に違反しています。", line: field.line))
    } else if name != expected {
      let expectedLabel = HarnessExtensionDiagnostic.safeLabel(expected)
      diagnostics.append(
        .error(
          .skillNameMismatch(expected: expected, actual: name),
          "スキル名「\(label)」がディレクトリ名「\(expectedLabel)」と一致しません。", line: field.line))
    }
  }

  private static func validateDescription(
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
