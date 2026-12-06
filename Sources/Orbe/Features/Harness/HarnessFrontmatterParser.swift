import Foundation

/// 外部依存なしの厳密 YAML 1.2 サブセット frontmatter パーサ。
/// トップレベル平坦マップ・単一行スカラー・ブロックスカラー・文字列配列のみを受理し、未知キーや未対応構文を拒否する。
enum HarnessFrontmatterParser {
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
    let frontmatterLines: [String]
    let body: String
  }

  static func parseSkill(data: Data, expectedName: String) -> SkillParseOutcome {
    var diagnostics = validateExpectedSkillName(expectedName)
    let parsed = parseDocumentMap(from: data)
    switch parsed {
    case .failure(let failure):
      diagnostics.append(failure.diagnostic)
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
      diagnostics.append(
        .error(.invalidRoleName(expectedName), "役割名「\(label)」が規約に違反しています。"))
    }
    switch parseDocumentMap(from: data) {
    case .failure(let failure):
      diagnostics.append(failure.diagnostic)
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
    let bytes = Array(data)
    guard String(bytes: bytes, encoding: .utf8) != nil else {
      throw ParseFailure(
        diagnostic: .error(.invalidUTF8, "UTF-8 として解釈できないバイト列が含まれています。"))
    }
    if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
      throw ParseFailure(diagnostic: .error(.bomNotAllowed, "UTF-8 BOM は使用できません。", line: 1))
    }

    let contentStart = try parseOpeningDelimiter(bytes)
    let (contentEnd, bodyStart) = try locateClosingDelimiter(bytes, from: contentStart)
    guard let fmText = String(bytes: bytes[contentStart..<contentEnd], encoding: .utf8) else {
      throw ParseFailure(
        diagnostic: .error(.invalidUTF8, "UTF-8 として解釈できないバイト列が含まれています。"))
    }
    let normalizedFM = fmText.replacingOccurrences(of: "\r\n", with: "\n")
    let lines: [String]
    if normalizedFM.isEmpty {
      lines = []
    } else {
      var split = normalizedFM.split(separator: "\n", omittingEmptySubsequences: false).map(
        String.init)
      if split.last == "" { split.removeLast() }
      lines = split
    }

    let rawBody = String(bytes: bytes[bodyStart...], encoding: .utf8) ?? ""
    let normalizedBody = rawBody.replacingOccurrences(of: "\r\n", with: "\n")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return ExtractedDocument(frontmatterLines: lines, body: normalizedBody)
  }

  private static func parseOpeningDelimiter(_ bytes: [UInt8]) throws -> Int {
    guard isTripleDash(bytes, at: 0) else {
      throw ParseFailure(
        diagnostic: .error(.missingFrontmatter, "先頭行は厳密な `---` で始まる必要があります。", line: 1))
    }
    if bytes.count == 3 {
      throw ParseFailure(
        diagnostic: .error(.unterminatedFrontmatter, "frontmatter の終端 `---` がありません。", line: 1))
    }
    if bytes[3] == UInt8(ascii: "\n") { return 4 }
    if bytes[3] == UInt8(ascii: "\r") {
      if bytes.count >= 5, bytes[4] == UInt8(ascii: "\n") { return 5 }
      throw ParseFailure(
        diagnostic: .error(.invalidLineEnding, "単独の CR 改行は使用できません。", line: 1))
    }
    throw ParseFailure(
      diagnostic: .error(.missingFrontmatter, "先頭行は厳密な `---` で始まる必要があります。", line: 1))
  }

  private static func locateClosingDelimiter(
    _ bytes: [UInt8], from start: Int
  ) throws -> (contentEnd: Int, bodyStart: Int) {
    let limit = HarnessFileConfinement.Limits.maxFrontmatterBytes
    var index = start
    var lineNumber = 2

    while index < bytes.count {
      try ensureFrontmatterLimit(offset: index - start, limit: limit, line: lineNumber)
      if let bodyStart = try matchClosingDelimiter(bytes, at: index, lineNumber: lineNumber) {
        return (index, bodyStart)
      }
      let nextIndex = try scanFrontmatterLine(
        bytes, from: index, contentStart: start, limit: limit, lineNumber: lineNumber)
      index = nextIndex
      lineNumber += 1
    }
    throw ParseFailure(
      diagnostic: .error(.unterminatedFrontmatter, "frontmatter の終端 `---` がありません。"))
  }

  private static func matchClosingDelimiter(
    _ bytes: [UInt8], at index: Int, lineNumber: Int
  ) throws -> Int? {
    guard isTripleDash(bytes, at: index) else { return nil }
    let after = index + 3
    if after == bytes.count { return after }
    if bytes[after] == UInt8(ascii: "\n") { return after + 1 }
    if bytes[after] == UInt8(ascii: "\r") {
      guard after + 1 < bytes.count, bytes[after + 1] == UInt8(ascii: "\n") else {
        throw ParseFailure(
          diagnostic: .error(.invalidLineEnding, "単独の CR 改行は使用できません。", line: lineNumber))
      }
      return after + 2
    }
    return nil
  }

  private static func scanFrontmatterLine(
    _ bytes: [UInt8], from start: Int, contentStart: Int, limit: Int, lineNumber: Int
  ) throws -> Int {
    var cursor = start
    while cursor < bytes.count, bytes[cursor] != UInt8(ascii: "\n") {
      if bytes[cursor] == 0 {
        throw ParseFailure(
          diagnostic: .error(.forbiddenCharacter, "NUL 文字は使用できません。", line: lineNumber))
      }
      if bytes[cursor] == UInt8(ascii: "\r") {
        guard cursor + 1 < bytes.count, bytes[cursor + 1] == UInt8(ascii: "\n") else {
          throw ParseFailure(
            diagnostic: .error(.invalidLineEnding, "単独の CR 改行は使用できません。", line: lineNumber))
        }
        try ensureFrontmatterLimit(
          offset: cursor + 2 - contentStart, limit: limit, line: lineNumber)
        return cursor + 2
      }
      cursor += 1
      try ensureFrontmatterLimit(offset: cursor - contentStart, limit: limit, line: lineNumber)
    }
    let nextIndex = cursor < bytes.count ? cursor + 1 : bytes.count
    try ensureFrontmatterLimit(offset: nextIndex - contentStart, limit: limit, line: lineNumber)
    return nextIndex
  }

  private static func ensureFrontmatterLimit(offset: Int, limit: Int, line: Int) throws {
    guard offset <= limit else {
      throw ParseFailure(
        diagnostic: .error(
          .frontmatterTooLarge, "frontmatter のサイズが上限（64 KiB）を超えています。", line: line))
    }
  }

  private static func isTripleDash(_ bytes: [UInt8], at index: Int) -> Bool {
    let dash = UInt8(ascii: "-")
    return index + 2 < bytes.count
      && bytes[index] == dash && bytes[index + 1] == dash && bytes[index + 2] == dash
  }
}
