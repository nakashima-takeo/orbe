import Foundation

extension HarnessFrontmatterParser {
  static func parseFlatMap(lines: [ScalarSlice], startLine: Int) throws -> [String: MapEntry] {
    try validateRawFrontmatterLines(lines, startLine: startLine)
    var result: [String: MapEntry] = [:]
    var index = 0

    while index < lines.count {
      let line = lines[index]
      let lineNumber = startLine + index
      if isBlankOrCommentLine(line) {
        index += 1
        continue
      }
      try rejectDisallowedTopLevelStart(line, lineNumber: lineNumber)

      let (key, afterColon) = try parseMappingKey(line, lineNumber: lineNumber)
      if result[key] != nil {
        let label = HarnessCatalogDiagnostic.safeLabel(key)
        throw ParseFailure(
          diagnostic: .error(.duplicateKey(key), "キー「\(label)」が重複しています。", line: lineNumber))
      }
      guard result.count < HarnessFileConfinement.Limits.maxFrontmatterKeys else {
        throw ParseFailure(
          diagnostic: .error(
            .tooManyFrontmatterKeys,
            "frontmatter のキー数が上限（64 件）を超えています。",
            line: lineNumber))
      }

      let rest = skipHorizontalSpaces(afterColon)
      let (value, nextIndex) = try parseEntryValue(
        key: key, rest: rest, lines: lines, index: index, startLine: startLine)
      result[key] = MapEntry(value: value, line: lineNumber)
      index = nextIndex
    }
    return result
  }

  private static func validateRawFrontmatterLines(
    _ lines: [ScalarSlice], startLine: Int
  ) throws {
    for (offset, line) in lines.enumerated()
    where HarnessCatalogIdentifier.containsForbiddenScalarCharacter(line) {
      let lineNumber = startLine + offset
      if !isBlankOrCommentLine(line), line.first == "\t" {
        throw ParseFailure(
          diagnostic: .error(.tabIndentation, "タブインデントは使用できません。", line: lineNumber))
      }
      throw ParseFailure(
        diagnostic: .error(.forbiddenCharacter, "禁止された制御文字が含まれています。", line: lineNumber))
    }
  }

  private static func parseEntryValue(
    key: String, rest: ScalarSlice, lines: [ScalarSlice], index: Int, startLine: Int
  ) throws -> (YAMLValue, Int) {
    let lineNumber = startLine + index
    if rest.isEmpty || rest.first == "#" {
      if let (items, nextIndex) = try parseOptionalBlockSequence(
        key: key, lines: lines, from: index + 1, startLine: startLine)
      {
        return (.sequence(items), nextIndex)
      }
      return (.null, index + 1)
    }
    if rest.first == "|" || rest.first == ">" {
      let (text, nextIndex) = try parseBlockScalar(
        header: rest, lines: lines, from: index + 1, startLine: startLine)
      return (.string(text), nextIndex)
    }
    if rest.first == "[" {
      let items = try parseFlowSequence(rest, key: key, lineNumber: lineNumber)
      return (.sequence(items), index + 1)
    }
    if rest.first == "{" {
      throw ParseFailure(
        diagnostic: .error(.unsupportedSyntax, "フローマップは使用できません。", line: lineNumber))
    }
    let scalar = try parseSingleLineScalar(rest, lineNumber: lineNumber)
    return (scalar, index + 1)
  }

  private static func parseOptionalBlockSequence(
    key: String, lines: [ScalarSlice], from start: Int, startLine: Int
  ) throws -> ([String], Int)? {
    var look = start
    while look < lines.count, isBlankOrCommentLine(lines[look]) {
      look += 1
    }
    guard look < lines.count else { return nil }
    let firstIndent = try countLeadingSpaces(lines[look], lineNumber: startLine + look)
    let firstTail = lines[look].dropFirst(firstIndent)
    guard firstTail.first == "-", isSequenceDashSeparator(firstTail.dropFirst().first) else {
      return nil
    }

    var items: [String] = []
    var index = look
    while index < lines.count {
      let lineNumber = startLine + index
      if isBlankOrCommentLine(lines[index]) {
        index += 1
        continue
      }
      let indent = try countLeadingSpaces(lines[index], lineNumber: lineNumber)
      let tail = lines[index].dropFirst(indent)
      if indent == 0, tail.first != "-" { break }
      guard indent == firstIndent else {
        throw ParseFailure(
          diagnostic: .error(.invalidIndentation, "配列要素のインデントが一致しません。", line: lineNumber))
      }
      guard tail.first == "-" else {
        throw ParseFailure(
          diagnostic: .error(.invalidSyntax, "配列要素は `- ` で始まる必要があります。", line: lineNumber))
      }
      let item = try parseBlockSequenceItem(
        afterDash: tail.dropFirst(), key: key, lineNumber: lineNumber)
      items.append(item)
      guard items.count <= HarnessFileConfinement.Limits.maxSequenceItems else {
        throw ParseFailure(
          diagnostic: .error(
            .tooManySequenceItems(key: key),
            "配列「\(HarnessCatalogDiagnostic.safeLabel(key))」の要素数が上限（1,024 件）を超えています。",
            line: lineNumber))
      }
      index += 1
    }
    return (items, index)
  }

  private static func parseBlockSequenceItem(
    afterDash: ScalarSlice, key: String, lineNumber: Int
  ) throws -> String {
    guard let first = afterDash.first else {
      throw ParseFailure(
        diagnostic: .error(.typeMismatch(key: key), "配列に空要素（null）は指定できません。", line: lineNumber))
    }
    guard isHorizontalSpace(first) else {
      throw ParseFailure(
        diagnostic: .error(.invalidSyntax, "配列要素は `- ` の後に空白が必要です。", line: lineNumber))
    }
    let body = skipHorizontalSpaces(afterDash)
    if body.isEmpty || body.first == "#" {
      throw ParseFailure(
        diagnostic: .error(.typeMismatch(key: key), "配列に空要素（null）は指定できません。", line: lineNumber))
    }
    if body.first == "-", isSequenceDashSeparator(body.dropFirst().first) {
      throw ParseFailure(
        diagnostic: .error(.unsupportedSyntax, "入れ子になった配列は使用できません。", line: lineNumber))
    }
    if body.first == "[" || body.first == "{" || body.first == "|" || body.first == ">" {
      throw ParseFailure(
        diagnostic: .error(.unsupportedSyntax, "配列要素は単一行文字列スカラーのみ指定できます。", line: lineNumber))
    }
    let parsed = try parseSingleLineScalar(body, lineNumber: lineNumber)
    guard case .string(let text) = parsed else {
      throw ParseFailure(
        diagnostic: .error(
          .typeMismatch(key: key),
          "配列「\(HarnessCatalogDiagnostic.safeLabel(key))」の要素は文字列である必要があります。",
          line: lineNumber))
    }
    return text
  }

  private static func isSequenceDashSeparator(_ scalar: UnicodeScalar?) -> Bool {
    guard let scalar else { return true }
    return isHorizontalSpace(scalar)
  }

  static func checkUnknownKeys(
    map: [String: MapEntry],
    allowed: Set<String>,
    diagnostics: inout [HarnessCatalogDiagnostic]
  ) {
    for (key, entry) in map.sorted(by: { $0.value.line < $1.value.line })
    where !allowed.contains(key) {
      let label = HarnessCatalogDiagnostic.safeLabel(key)
      let appended = HarnessCatalogDiagnostic.appendBounded(
        .error(.unknownKey(key), "未定義のキー「\(label)」は使用できません。", line: entry.line),
        into: &diagnostics)
      if !appended { break }
    }
  }

  static func validateExpectedSkillName(_ name: String) -> [HarnessCatalogDiagnostic] {
    if HarnessCatalogIdentifier.isReservedSkillName(name) {
      return [.error(.reservedSkillName(name), "スキル名「\(name)」は予約されているため使用できません。")]
    }
    if !HarnessCatalogIdentifier.isValidSkillName(name) {
      let label = HarnessCatalogDiagnostic.safeLabel(name)
      return [.error(.invalidSkillName(name), "スキル名「\(label)」が規約に違反しています。")]
    }
    return []
  }

  static func validateSkillNameField(
    entry: MapEntry?,
    expectedName: String,
    diagnostics: inout [HarnessCatalogDiagnostic]
  ) -> String? {
    guard let entry else {
      HarnessCatalogDiagnostic.appendBounded(
        .error(.missingRequiredKey("name"), "必須キー「name」がありません。"), into: &diagnostics)
      return nil
    }
    guard case .string(let name) = entry.value else {
      HarnessCatalogDiagnostic.appendBounded(
        .error(.typeMismatch(key: "name"), "キー「name」は文字列である必要があります。", line: entry.line),
        into: &diagnostics)
      return nil
    }
    if HarnessCatalogIdentifier.isReservedSkillName(name) {
      if expectedName != name {
        HarnessCatalogDiagnostic.appendBounded(
          .error(
            .reservedSkillName(name), "スキル名「\(name)」は予約されているため使用できません。", line: entry.line),
          into: &diagnostics)
      }
      return nil
    }
    if !HarnessCatalogIdentifier.isValidSkillName(name) {
      let label = HarnessCatalogDiagnostic.safeLabel(name)
      HarnessCatalogDiagnostic.appendBounded(
        .error(.invalidSkillName(name), "スキル名「\(label)」が規約に違反しています。", line: entry.line),
        into: &diagnostics)
      return nil
    }
    if name != expectedName {
      let exp = HarnessCatalogDiagnostic.safeLabel(expectedName)
      let act = HarnessCatalogDiagnostic.safeLabel(name)
      HarnessCatalogDiagnostic.appendBounded(
        .error(
          .skillNameMismatch(expected: expectedName, actual: name),
          "スキル名「\(act)」がディレクトリ名「\(exp)」と一致しません。",
          line: entry.line),
        into: &diagnostics)
      return nil
    }
    return name
  }

  static func validateDescriptionField(
    entry: MapEntry?,
    diagnostics: inout [HarnessCatalogDiagnostic]
  ) -> String? {
    guard let entry else {
      HarnessCatalogDiagnostic.appendBounded(
        .error(.missingRequiredKey("description"), "必須キー「description」がありません。"),
        into: &diagnostics)
      return nil
    }
    guard case .string(let raw) = entry.value else {
      HarnessCatalogDiagnostic.appendBounded(
        .error(
          .typeMismatch(key: "description"), "キー「description」は文字列である必要があります。",
          line: entry.line),
        into: &diagnostics)
      return nil
    }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      HarnessCatalogDiagnostic.appendBounded(
        .error(.emptyValue(key: "description"), "キー「description」は空にできません。", line: entry.line),
        into: &diagnostics)
      return nil
    }
    return trimmed
  }

  static func validateReferenceListField(
    key: String,
    entry: MapEntry?,
    isSkill: Bool,
    diagnostics: inout [HarnessCatalogDiagnostic]
  ) -> [String] {
    guard let entry else { return [] }
    guard case .sequence(let rawItems) = entry.value else {
      HarnessCatalogDiagnostic.appendBounded(
        .error(.typeMismatch(key: key), "キー「\(key)」は文字列配列である必要があります。", line: entry.line),
        into: &diagnostics)
      return []
    }
    var seen: Set<String> = []
    var warned: Set<String> = []
    var deduped: [String] = []
    for item in rawItems {
      if let invalidDiag = validateReferenceItem(item, key: key, isSkill: isSkill, line: entry.line)
      {
        if !HarnessCatalogDiagnostic.appendBounded(invalidDiag, into: &diagnostics) { break }
        continue
      }
      if seen.insert(item).inserted {
        deduped.append(item)
      } else if warned.insert(item).inserted {
        let diag = HarnessCatalogDiagnostic.warning(
          .duplicateReference(key: key, name: item),
          "キー「\(key)」に「\(item)」が重複指定されています。",
          line: entry.line)
        if !HarnessCatalogDiagnostic.appendBounded(diag, into: &diagnostics) { break }
      }
    }
    return deduped
  }

  private static func validateReferenceItem(
    _ item: String, key: String, isSkill: Bool, line: Int
  ) -> HarnessCatalogDiagnostic? {
    if isSkill, HarnessCatalogIdentifier.isReservedSkillName(item) {
      return .error(
        .reservedSkillName(item), "スキル名「\(item)」は予約されているため使用できません。", line: line)
    }
    let valid =
      isSkill
      ? HarnessCatalogIdentifier.isValidSkillName(item)
      : HarnessCatalogIdentifier.isValidRoleName(item)
    guard !valid else { return nil }
    let label = HarnessCatalogDiagnostic.safeLabel(item)
    let code: HarnessCatalogDiagnosticCode =
      isSkill ? .invalidSkillName(item) : .invalidRoleName(item)
    let kindLabel = isSkill ? "スキル名" : "役割名"
    return .error(code, "キー「\(key)」の\(kindLabel)「\(label)」が規約に違反しています。", line: line)
  }
}
