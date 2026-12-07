import Foundation

/// 外部依存なしの厳密 YAML 1.2 サブセット frontmatter パーサ。
/// トップレベル平坦マップ・単一行スカラー・ブロックスカラー・文字列配列のみを受理し、未知キーや未対応構文を拒否する。
enum HarnessFrontmatterParser {
  typealias ScalarSlice = Substring.UnicodeScalarView

  struct ParsedSkill: Equatable, Sendable {
    let name: String
    let description: String
    let body: String
  }

  struct ParsedRole: Equatable, Sendable {
    let description: String
    let body: String
    let allowedSkills: [String]
    let allowedRoles: [String]
  }

  struct SkillParseOutcome: Equatable, Sendable {
    let value: ParsedSkill?
    let diagnostics: [HarnessCatalogDiagnostic]
  }

  struct RoleParseOutcome: Equatable, Sendable {
    let value: ParsedRole?
    let diagnostics: [HarnessCatalogDiagnostic]
  }

  enum YAMLValue: Equatable {
    case string(String)
    case sequence([String])
    case null
    case bool
    case number
  }

  struct MapEntry {
    let value: YAMLValue
    let line: Int
  }

  struct ParseFailure: Error {
    let diagnostic: HarnessCatalogDiagnostic
  }

  struct ExtractedDocument {
    let frontmatterLines: [ScalarSlice]
    let body: String
  }

  private struct LocatedFrontmatter {
    let lineRanges: [Range<String.Index>]
    let bodyStart: String.Index
    let closingLine: Int
  }

  private struct ScannedLine {
    let range: Range<String.Index>
    let nextIndex: String.Index
    let nextOffset: Int
  }

  static func parseSkill(data: Data, expectedName: String) -> SkillParseOutcome {
    var diagnostics = validateExpectedSkillName(expectedName)
    switch parseDocumentMap(from: data) {
    case .failure(let failure):
      HarnessCatalogDiagnostic.appendBounded(failure.diagnostic, into: &diagnostics)
      return SkillParseOutcome(value: nil, diagnostics: diagnostics)
    case .success(let (document, map)):
      checkUnknownKeys(map: map, allowed: ["name", "description"], diagnostics: &diagnostics)
      let name = validateSkillNameField(
        entry: map["name"], expectedName: expectedName, diagnostics: &diagnostics)
      let description = validateDescriptionField(
        entry: map["description"], diagnostics: &diagnostics)
      let hasError = diagnostics.contains { $0.severity == .error }
      guard !hasError, let name, let description else {
        return SkillParseOutcome(value: nil, diagnostics: diagnostics)
      }
      return SkillParseOutcome(
        value: ParsedSkill(name: name, description: description, body: document.body),
        diagnostics: diagnostics
      )
    }
  }

  static func parseRole(data: Data, expectedName: String) -> RoleParseOutcome {
    var diagnostics: [HarnessCatalogDiagnostic] = []
    if !HarnessCatalogIdentifier.isValidRoleName(expectedName) {
      let label = HarnessCatalogDiagnostic.safeLabel(expectedName)
      HarnessCatalogDiagnostic.appendBounded(
        .error(.invalidRoleName(expectedName), "役割名「\(label)」が規約に違反しています。"),
        into: &diagnostics)
    }
    switch parseDocumentMap(from: data) {
    case .failure(let failure):
      HarnessCatalogDiagnostic.appendBounded(failure.diagnostic, into: &diagnostics)
      return RoleParseOutcome(value: nil, diagnostics: diagnostics)
    case .success(let (document, map)):
      checkUnknownKeys(
        map: map, allowed: ["description", "allowed-skills", "allowed-roles"],
        diagnostics: &diagnostics)
      let description = validateDescriptionField(
        entry: map["description"], diagnostics: &diagnostics)
      let allowedSkills = validateReferenceListField(
        key: "allowed-skills", entry: map["allowed-skills"], isSkill: true,
        diagnostics: &diagnostics)
      let allowedRoles = validateReferenceListField(
        key: "allowed-roles", entry: map["allowed-roles"], isSkill: false,
        diagnostics: &diagnostics)
      let hasError = diagnostics.contains { $0.severity == .error }
      guard !hasError, let description else {
        return RoleParseOutcome(value: nil, diagnostics: diagnostics)
      }
      return RoleParseOutcome(
        value: ParsedRole(
          description: description,
          body: document.body,
          allowedSkills: allowedSkills,
          allowedRoles: allowedRoles
        ),
        diagnostics: diagnostics
      )
    }
  }

  private static func parseDocumentMap(
    from data: Data
  ) -> Result<(ExtractedDocument, [String: MapEntry]), ParseFailure> {
    do {
      let document = try extractDocument(from: data)
      let map = try parseFlatMap(lines: document.frontmatterLines, startLine: 2)
      return .success((document, map))
    } catch let failure as ParseFailure {
      return .failure(failure)
    } catch {
      return .failure(ParseFailure(diagnostic: .error(.invalidSyntax, "frontmatter の解析に失敗しました。")))
    }
  }

  private static func extractDocument(from data: Data) throws -> ExtractedDocument {
    guard data.count <= HarnessFileConfinement.Limits.maxMarkdownBytes else {
      throw ParseFailure(diagnostic: .error(.fileTooLarge, "ファイルサイズが上限（1 MiB）を超えています。"))
    }
    guard let fullText = String(validating: data, as: UTF8.self) else {
      throw ParseFailure(
        diagnostic: .error(.invalidUTF8, "UTF-8 として解釈できないバイト列が含まれています。"))
    }
    let utf8 = fullText.utf8
    if utf8.starts(with: [0xEF, 0xBB, 0xBF]) {
      throw ParseFailure(diagnostic: .error(.bomNotAllowed, "UTF-8 BOM は使用できません。", line: 1))
    }

    let contentStart = try parseOpeningDelimiter(utf8)
    let located = try locateClosingDelimiter(utf8, from: contentStart)
    let frontmatterLines = located.lineRanges.map { fullText.unicodeScalars[$0] }

    if let nulLine = findBodyNulLine(utf8[located.bodyStart...], startLine: located.closingLine + 1)
    {
      throw ParseFailure(
        diagnostic: .error(.forbiddenCharacter, "本文に NUL バイトは使用できません。", line: nulLine))
    }
    let normalizedBody = HarnessInstructionText.normalizeForPrompt(
      String(fullText.unicodeScalars[located.bodyStart...]))
    return ExtractedDocument(frontmatterLines: frontmatterLines, body: normalizedBody)
  }

  private static func parseOpeningDelimiter(_ utf8: String.UTF8View) throws -> String.Index {
    guard let after = matchTripleDash(utf8, at: utf8.startIndex) else {
      throw ParseFailure(
        diagnostic: .error(.missingFrontmatter, "先頭行は厳密な `---` で始まる必要があります。", line: 1))
    }
    if after == utf8.endIndex {
      throw ParseFailure(
        diagnostic: .error(.unterminatedFrontmatter, "frontmatter の終端 `---` がありません。", line: 1))
    }
    if utf8[after] == 0x0A { return utf8.index(after: after) }
    if utf8[after] == 0x0D {
      let next = utf8.index(after: after)
      if next < utf8.endIndex, utf8[next] == 0x0A {
        return utf8.index(after: next)
      }
      throw ParseFailure(
        diagnostic: .error(.invalidLineEnding, "単独の CR 改行は使用できません。", line: 1))
    }
    throw ParseFailure(
      diagnostic: .error(.missingFrontmatter, "先頭行は厳密な `---` で始まる必要があります。", line: 1))
  }

  private static func locateClosingDelimiter(
    _ utf8: String.UTF8View, from start: String.Index
  ) throws -> LocatedFrontmatter {
    let limit = HarnessFileConfinement.Limits.maxFrontmatterBytes
    var index = start
    var offset = 0
    var lineNumber = 2
    var lineRanges: [Range<String.Index>] = []

    while index < utf8.endIndex {
      try ensureFrontmatterLimit(offset: offset, limit: limit, line: lineNumber)
      if let bodyStart = try matchClosingDelimiter(utf8, at: index, lineNumber: lineNumber) {
        return LocatedFrontmatter(
          lineRanges: lineRanges, bodyStart: bodyStart, closingLine: lineNumber)
      }
      let scanned = try scanFrontmatterLine(
        utf8, from: index, startOffset: offset, limit: limit, lineNumber: lineNumber)
      lineRanges.append(scanned.range)
      index = scanned.nextIndex
      offset = scanned.nextOffset
      lineNumber += 1
    }
    throw ParseFailure(
      diagnostic: .error(.unterminatedFrontmatter, "frontmatter の終端 `---` がありません。"))
  }

  private static func matchClosingDelimiter(
    _ utf8: String.UTF8View, at index: String.Index, lineNumber: Int
  ) throws -> String.Index? {
    guard let after = matchTripleDash(utf8, at: index) else { return nil }
    if after == utf8.endIndex { return after }
    if utf8[after] == 0x0A { return utf8.index(after: after) }
    if utf8[after] == 0x0D {
      let next = utf8.index(after: after)
      guard next < utf8.endIndex, utf8[next] == 0x0A else {
        throw ParseFailure(
          diagnostic: .error(.invalidLineEnding, "単独の CR 改行は使用できません。", line: lineNumber))
      }
      return utf8.index(after: next)
    }
    return nil
  }

  private static func scanFrontmatterLine(
    _ utf8: String.UTF8View, from start: String.Index, startOffset: Int, limit: Int, lineNumber: Int
  ) throws -> ScannedLine {
    var cursor = start
    var offset = startOffset
    while cursor < utf8.endIndex, utf8[cursor] != 0x0A {
      let byte = utf8[cursor]
      if byte == 0x00 {
        throw ParseFailure(
          diagnostic: .error(.forbiddenCharacter, "NUL 文字は使用できません。", line: lineNumber))
      }
      if byte == 0x0D {
        let next = utf8.index(after: cursor)
        guard next < utf8.endIndex, utf8[next] == 0x0A else {
          throw ParseFailure(
            diagnostic: .error(.invalidLineEnding, "単独の CR 改行は使用できません。", line: lineNumber))
        }
        offset += 2
        try ensureFrontmatterLimit(offset: offset, limit: limit, line: lineNumber)
        return ScannedLine(
          range: start..<cursor, nextIndex: utf8.index(after: next), nextOffset: offset)
      }
      cursor = utf8.index(after: cursor)
      offset += 1
      try ensureFrontmatterLimit(offset: offset, limit: limit, line: lineNumber)
    }
    if cursor < utf8.endIndex {
      offset += 1
      try ensureFrontmatterLimit(offset: offset, limit: limit, line: lineNumber)
      return ScannedLine(
        range: start..<cursor, nextIndex: utf8.index(after: cursor), nextOffset: offset)
    }
    return ScannedLine(range: start..<cursor, nextIndex: utf8.endIndex, nextOffset: offset)
  }

  private static func findBodyNulLine(_ bodyUtf8: Substring.UTF8View, startLine: Int) -> Int? {
    var line = startLine
    var index = bodyUtf8.startIndex
    while index < bodyUtf8.endIndex {
      let byte = bodyUtf8[index]
      if byte == 0x00 { return line }
      if byte == 0x0A {
        line += 1
        index = bodyUtf8.index(after: index)
      } else if byte == 0x0D {
        line += 1
        let next = bodyUtf8.index(after: index)
        if next < bodyUtf8.endIndex, bodyUtf8[next] == 0x0A {
          index = bodyUtf8.index(after: next)
        } else {
          index = next
        }
      } else {
        index = bodyUtf8.index(after: index)
      }
    }
    return nil
  }

  private static func ensureFrontmatterLimit(offset: Int, limit: Int, line: Int) throws {
    guard offset <= limit else {
      throw ParseFailure(
        diagnostic: .error(
          .frontmatterTooLarge, "frontmatter のサイズが上限（64 KiB）を超えています。", line: line))
    }
  }

  private static func matchTripleDash(
    _ utf8: String.UTF8View, at index: String.Index
  ) -> String.Index? {
    var cursor = index
    for _ in 0..<3 {
      guard cursor < utf8.endIndex, utf8[cursor] == 0x2D else { return nil }
      cursor = utf8.index(after: cursor)
    }
    return cursor
  }
}
