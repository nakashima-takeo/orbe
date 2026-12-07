import Foundation
import XCTest

@testable import Orbe

/// `HarnessFrontmatterParser` の frontmatter 枠・文字コード・サイズ上限・識別子規約・
/// スキーマ検証・重複参照警告・診断ラベル無害化を守る。
///
/// 壊れると何が起きるか: 他ツール向け未対応キーや綴り誤りが無言で無視される、予約コマンド `/model`
/// と衝突するスキルが登録される、または制御文字・Bidi を含む外部名が診断表示を汚染する。
final class HarnessFrontmatterParserTests: OrbeTestCase {
  /// 正常なスキル・役割を CRLF 正規化込みで解析し、空本文と本文中の `---` 水平線を保持する。
  func testValidSkillAndRolePreserveBodyHorizontalRuleAndCRLF() {
    let skillDoc =
      "---\r\nname: review-1_a\r\ndescription: コード確認\r\n---\r\n\r\n一行目\r\n---\r\n二行目\r\n"
    let skill = HarnessFrontmatterParser.parseSkill(
      data: Data(skillDoc.utf8), expectedName: "review-1_a")
    XCTAssertEqual(skill.diagnostics, [])
    XCTAssertEqual(
      skill.value,
      .init(name: "review-1_a", description: "コード確認", body: "一行目\n---\n二行目"))

    let roleDoc = "---\ndescription: 最小役割\n---\n"
    let role = HarnessFrontmatterParser.parseRole(data: Data(roleDoc.utf8), expectedName: "model")
    XCTAssertEqual(role.diagnostics, [], "役割名では model を許可")
    XCTAssertEqual(
      role.value,
      .init(description: "最小役割", body: "", allowedSkills: [], allowedRoles: []))
  }

  /// 文字コード・BOM・枠・改行・サイズ上限（64 KiB frontmatter / 1 MiB ファイル）を拒否する。
  func testFramingEncodingAndSizeLimits() {
    assertSkillError(Data([0xFF, 0xFE]), .invalidUTF8)
    assertSkillError(Data("\u{FEFF}---\nname: s\ndescription: d\n---\n".utf8), .bomNotAllowed)
    assertSkillError(Data("\n---\nname: s\ndescription: d\n---\n".utf8), .missingFrontmatter)
    assertSkillError(Data(" ---\nname: s\ndescription: d\n---\n".utf8), .missingFrontmatter)
    assertSkillError(Data("--- \nname: s\ndescription: d\n---\n".utf8), .missingFrontmatter)
    assertSkillError(Data("---\nname: s\ndescription: d\n".utf8), .unterminatedFrontmatter)
    assertSkillError(Data("---\nname: s\rdescription: d\n---\n".utf8), .invalidLineEnding)
    assertSkillError(Data("---\nname: s\ndescription: a\0b\n---\n".utf8), .forbiddenCharacter)

    let header = "name: s\ndescription: "
    let exactBody = String(
      repeating: "a",
      count: HarnessFileConfinement.Limits.maxFrontmatterBytes - header.utf8.count - 1)
    let exact = HarnessFrontmatterParser.parseSkill(
      data: Data("---\n\(header)\(exactBody)\n---\n".utf8), expectedName: "s")
    XCTAssertNotNil(exact.value, "64 KiB ちょうどは受理")
    assertSkillError(
      Data("---\n\(header)\(exactBody)x\n---\n".utf8), .frontmatterTooLarge)

    let overFile = Data(count: HarnessFileConfinement.Limits.maxMarkdownBytes + 1)
    assertSkillError(overFile, .fileTooLarge)
  }

  /// 識別子規約（1〜64 B・先頭英数字・ASCII 小文字）・予約スキル名 `model`・`expectedName` 一致を守る。
  func testIdentifierRulesReservedModelAndNameMismatch() {
    let maxName = String(repeating: "a", count: 64)
    let ok = HarnessFrontmatterParser.parseSkill(
      data: Data("---\nname: \(maxName)\ndescription: d\n---\n".utf8), expectedName: maxName)
    XCTAssertNotNil(ok.value, "64 バイトちょうどは受理")

    let tooLong = maxName + "b"
    assertSkillError(
      Data("---\nname: \(tooLong)\ndescription: d\n---\n".utf8),
      .invalidSkillName(tooLong), expectedName: tooLong)

    for bad in ["-lead", "_lead", "Upper", "日本語", "a.b"] {
      XCTAssertFalse(HarnessCatalogIdentifier.isValidRoleName(bad), "不正名: \(bad)")
    }

    assertSkillError(
      Data("---\nname: model\ndescription: d\n---\n".utf8),
      .reservedSkillName("model"), expectedName: "model")
    assertSkillError(
      Data("---\nname: other\ndescription: d\n---\n".utf8),
      .skillNameMismatch(expected: "dir-name", actual: "other"), expectedName: "dir-name")
  }

  /// 未知キー・重複キー・必須キー欠落・空白のみ説明を拒否し、配列重複は初出順重複排除＋警告 1 件に留める。
  func testSchemaRejectionDuplicateReferenceWarningAndSequenceLimit() {
    assertSkillError(
      Data("---\nname: s\ndescription: d\nargument-hint: x\n---\n".utf8),
      .unknownKey("argument-hint"))
    assertSkillError(
      Data("---\nname: s\nname: s\ndescription: d\n---\n".utf8),
      .duplicateKey("name"))
    assertSkillError(Data("---\nname: s\n---\n".utf8), .missingRequiredKey("description"))
    assertSkillError(
      Data("---\nname: s\ndescription: \"   \"\n---\n".utf8), .emptyValue(key: "description"))

    let roleUnknown = HarnessFrontmatterParser.parseRole(
      data: Data("---\nname: r\ndescription: d\nallowed_skills: []\n---\n".utf8), expectedName: "r")
    XCTAssertNil(roleUnknown.value)
    XCTAssertEqual(
      roleUnknown.diagnostics.map(\.code), [.unknownKey("name"), .unknownKey("allowed_skills")])

    let dupRole = HarnessFrontmatterParser.parseRole(
      data: Data("---\ndescription: d\nallowed-skills: [b, a, b, b, c]\n---\n".utf8),
      expectedName: "r")
    XCTAssertEqual(dupRole.value?.allowedSkills, ["b", "a", "c"], "初出順で重複排除")
    XCTAssertEqual(dupRole.diagnostics.count, 1, "3 回以上重複しても警告は 1 件")
    XCTAssertEqual(dupRole.diagnostics.first?.severity, .warning)
    XCTAssertEqual(
      dupRole.diagnostics.first?.code, .duplicateReference(key: "allowed-skills", name: "b"))

    let maxItems = Array(repeating: "s", count: HarnessFileConfinement.Limits.maxSequenceItems)
      .joined(separator: ", ")
    let atLimit = HarnessFrontmatterParser.parseRole(
      data: Data("---\ndescription: d\nallowed-skills: [\(maxItems)]\n---\n".utf8),
      expectedName: "r")
    XCTAssertNotNil(atLimit.value, "1,024 件ちょうどは受理")
    let over = HarnessFrontmatterParser.parseRole(
      data: Data("---\ndescription: d\nallowed-skills: [\(maxItems), s]\n---\n".utf8),
      expectedName: "r")
    XCTAssertNil(over.value)
    XCTAssertTrue(
      over.diagnostics.contains { $0.code == .tooManySequenceItems(key: "allowed-skills") })
  }

  /// 本文の NUL を改行混在でも正確な行番号で拒否し、単独 CR を LF 化して先頭 BOM を保持する。
  func testBodyRejectsNulWithLineNumberNormalizesBareCRAndPreservesBom() {
    let bodyWithNul = "---\nname: s\ndescription: d\n---\nl1\r\nl2\rl3\na\0b\n"
    let rejected = HarnessFrontmatterParser.parseSkill(
      data: Data(bodyWithNul.utf8), expectedName: "s")
    XCTAssertNil(rejected.value)
    XCTAssertEqual(rejected.diagnostics.first?.code, .forbiddenCharacter)
    XCTAssertEqual(rejected.diagnostics.first?.line, 8, "CRLF・単独 CR・LF を各 1 行として数える")

    let bomAndCr = "---\nname: s\ndescription: d\n---\n\u{FEFF}a\rb\r\nc\r"
    let parsed = HarnessFrontmatterParser.parseSkill(
      data: Data(bomAndCr.utf8), expectedName: "s")
    XCTAssertEqual(parsed.diagnostics, [])
    XCTAssertEqual(
      parsed.value.map { Array($0.body.utf8) },
      Array("\u{FEFF}a\nb\nc".utf8), "単独 CR を LF 化し先頭 BOM を保持する")

    let lineNormalized = HarnessInstructionText.normalizeLineEndings("\u{FEFF}a\r\nb\rc")
    XCTAssertEqual(Array(lineNormalized.utf8), Array("\u{FEFF}a\nb\nc".utf8))
  }

  /// frontmatter キー数上限（64 件）と 1 エントリ診断上限（64 件）の境界を守る。
  func testFrontmatterKeyCountAndEntryDiagnosticLimits() {
    let keyCap = HarnessFileConfinement.Limits.maxFrontmatterKeys
    let extraKeys64 = (1...(keyCap - 2)).map { "k\($0): v" }.joined(separator: "\n")
    let atKeyLimit = HarnessFrontmatterParser.parseSkill(
      data: Data("---\nname: s\ndescription: d\n\(extraKeys64)\n---\n".utf8),
      expectedName: "s")
    XCTAssertNil(atKeyLimit.value)
    XCTAssertFalse(atKeyLimit.diagnostics.contains { $0.code == .tooManyFrontmatterKeys })
    XCTAssertEqual(atKeyLimit.diagnostics.count, keyCap - 2)

    let overKeyLimit = HarnessFrontmatterParser.parseSkill(
      data: Data("---\nname: s\ndescription: d\n\(extraKeys64)\nk_over: v\n---\n".utf8),
      expectedName: "s")
    XCTAssertNil(overKeyLimit.value)
    XCTAssertEqual(overKeyLimit.diagnostics.map(\.code), [.tooManyFrontmatterKeys])
    XCTAssertEqual(overKeyLimit.diagnostics.first?.line, keyCap + 2)

    let diagCap = HarnessFileConfinement.Limits.maxEntryDiagnostics
    let dup64 = (0..<diagCap).flatMap { ["s\($0)", "s\($0)"] }.joined(separator: ", ")
    let atDiagLimit = HarnessFrontmatterParser.parseRole(
      data: Data("---\ndescription: d\nallowed-skills: [\(dup64)]\n---\n".utf8),
      expectedName: "r")
    XCTAssertNotNil(atDiagLimit.value, "警告 64 件ちょうどは切り捨てず有効")
    XCTAssertEqual(atDiagLimit.diagnostics.count, diagCap)
    XCTAssertTrue(atDiagLimit.diagnostics.allSatisfy { $0.severity == .warning })

    let dup65 = dup64 + ", s_over, s_over"
    let overDiagLimit = HarnessFrontmatterParser.parseRole(
      data: Data("---\ndescription: d\nallowed-skills: [\(dup65)]\n---\n".utf8),
      expectedName: "r")
    XCTAssertNil(overDiagLimit.value, "65 件目到達時はエラー差し替えで不正化")
    XCTAssertEqual(overDiagLimit.diagnostics.count, diagCap)
    XCTAssertEqual(overDiagLimit.diagnostics.last?.severity, .error)
    XCTAssertEqual(overDiagLimit.diagnostics.last?.code, .diagnosticLimitExceeded)
  }

  /// 制御文字や Bidi 書式文字を含む外部名が診断メッセージへ生で混入しない。
  func testDiagnosticMessagesSanitizeControlAndBidiCharacters() {
    let hostile = "evil\u{202E}\u{0007}\nname"
    let outcome = HarnessFrontmatterParser.parseSkill(
      data: Data("---\nname: ok\ndescription: d\n---\n".utf8), expectedName: hostile)
    XCTAssertNil(outcome.value)
    for diag in outcome.diagnostics {
      XCTAssertFalse(diag.message.contains("\u{202E}"))
      XCTAssertFalse(diag.message.contains("\u{0007}"))
      XCTAssertFalse(diag.message.contains("\n"))
    }
  }

  func assertSkillError(
    _ data: Data,
    _ code: HarnessCatalogDiagnosticCode,
    expectedName: String = "s",
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    let outcome = HarnessFrontmatterParser.parseSkill(data: data, expectedName: expectedName)
    XCTAssertNil(outcome.value, "失敗すべき入力が成功した", file: file, line: line)
    XCTAssertTrue(
      outcome.diagnostics.contains { $0.severity == .error && $0.code == code },
      "期待コード \(code) が見つからない（実際: \(outcome.diagnostics.map(\.code))）",
      file: file, line: line)
  }

  func assertRoleError(
    _ data: Data,
    _ code: HarnessCatalogDiagnosticCode,
    expectedName: String = "r",
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    let outcome = HarnessFrontmatterParser.parseRole(data: data, expectedName: expectedName)
    XCTAssertNil(outcome.value, "失敗すべき入力が成功した", file: file, line: line)
    XCTAssertTrue(
      outcome.diagnostics.contains { $0.severity == .error && $0.code == code },
      "期待コード \(code) が見つからない（実際: \(outcome.diagnostics.map(\.code))）",
      file: file, line: line)
  }
}
