import Foundation
import XCTest

@testable import Orbe

/// `SKILL.md` の文書枠（`---` 行・改行）と frontmatter の上限、`name`・`description` 検証、他ツール向けキー（入れ子含む）の
/// 読み飛ばし、読み飛ばし中も止める不正構文を守る。
final class HarnessSkillDocumentParserTests: OrbeTestCase {
  func testOtherToolKeysIncludingNestedBlocksAreIgnored() {
    let document = """
      ---
      # 他ツール向けの任意キー
      license: Apache-2.0
      metadata:
        author: someone
        nested:
          depth: 2
      allowed-tools:
      - Read
      - Bash
      argument-hint: "[path]"
      x.vendor.flag: true
      name: review
      description: コードを確認する
      ---

      手順
      """

    let outcome = parse(document, expected: "review")

    XCTAssertEqual(outcome.diagnostics, [])
    XCTAssertEqual(outcome.description, "コードを確認する")
    XCTAssertEqual(outcome.body, "手順")
  }

  func testMalformedStructureIsRejectedEvenInsideIgnoredKeys() {
    assertRejected([
      "列 0 のタブ": ("name: s\ndescription: d\n\tlicense: x", .tabIndentation),
      "重複キー": ("name: s\ndescription: d\nlicense: a\nlicense: b", .duplicateKey("license")),
      "name 直後のインデント行": ("name: s\n  extra\ndescription: d", .invalidIndentation),
      "無視するキーの値の Bidi 制御": (
        "name: s\ndescription: d\nmetadata:\n  x: a\u{202E}b", .forbiddenCharacter
      ),
      "値ありキーに続く列 0 の配列行": ("name: s\ndescription: d\nlicense: x\n- item", .unsupportedSyntax),
      "引用符の閉じ忘れ": ("name: s\ndescription: \"d", .invalidSyntax),
    ])
  }

  func testNameMustMatchDirectoryAndModelIsReservedOnlyOutsidePlugins() {
    XCTAssertEqual(
      parse("---\nname: model\ndescription: d\n---\n", expected: "model").diagnostics.map(\.code),
      [.reservedSkillName("model")])
    XCTAssertNotNil(
      parse("---\nname: model\ndescription: d\n---\n", expected: "model", inPlugin: true).body)
    XCTAssertEqual(
      parse("---\nname: other\ndescription: d\n---\n", expected: "s").diagnostics.map(\.code),
      [.skillNameMismatch(expected: "s", actual: "other")])
  }

  func testDescriptionIsRequiredNonEmptyString() {
    assertRejected([
      "欠落": ("name: s", .missingRequiredKey("description")),
      "空白だけ": ("name: s\ndescription: '  '", .emptyValue(key: "description")),
      "真偽値": ("name: s\ndescription: true", .typeMismatch(key: "description")),
    ])
  }

  func testQuotedAndBlockScalarsAreDecodedAsText() {
    let cases: KeyValuePairs<String, (line: String, decoded: String)> = [
      "二重引用符とエスケープ": (#"description: "a\tb \"c\"""#, "a\tb \"c\""),
      "単一引用符": ("description: 'it''s'", "it's"),
      "折り畳みブロック": ("description: >\n  一行目\n  続き\n\n  段落", "一行目 続き\n段落"),
      "リテラルブロック": ("description: |\n  一行目\n  二行目", "一行目\n二行目"),
      "行末コメント": ("description: 説明 # 注記", "説明"),
    ]
    for (label, scalar) in cases {
      let outcome = parse("---\nname: s\n\(scalar.line)\n---\n", expected: "s")
      XCTAssertEqual(outcome.description, scalar.decoded, label)
    }
  }

  func testDocumentNeedsDashLinesAndAcceptsOnlyLFOrCRLF() {
    let crlf = parse("---\r\nname: s\r\ndescription: d\r\n---\r\n本文\r\n", expected: "s")
    XCTAssertEqual(crlf.diagnostics, [])
    XCTAssertEqual(crlf.body, "本文")
    assertDocumentRejected([
      "frontmatter なし": ("name: s\ndescription: d\n", .missingFrontmatter),
      "終端の --- なし": ("---\nname: s\ndescription: d\n", .unterminatedFrontmatter),
      "単独の CR 改行": ("---\nname: s\rdescription: d\n---\n", .invalidLineEnding),
    ])
  }

  func testFrontmatterSizeAndKeyCountAreBounded() {
    let maxKeys = HarnessFileConfinement.Limits.maxFrontmatterKeys
    let keys = { (count: Int) in (0..<count).map { "x\($0): v" }.joined(separator: "\n") }
    let padding = { (bytes: Int) in "pad: " + String(repeating: "a", count: bytes) }
    for (frontmatter, label) in [(keys(maxKeys - 2), "キー 64 件"), (padding(60_000), "60 KB")] {
      XCTAssertNotNil(
        parse("---\nname: s\ndescription: d\n\(frontmatter)\n---\n", expected: "s").body, label)
    }
    assertRejected([
      "キー 65 件": ("name: s\ndescription: d\n\(keys(maxKeys - 1))", .tooManyFrontmatterKeys),
      "64 KiB 超": ("name: s\ndescription: d\n\(padding(70_000))", .frontmatterTooLarge),
    ])
  }

  func testInvalidEscapeInDoubleQuotedValueIsRejected() {
    assertRejected([
      "未知のエスケープ": (#"name: s\#ndescription: "a\qb""#, .invalidEscape),
      "孤立サロゲート": (#"name: s\#ndescription: "\uD800""#, .invalidEscape),
    ])
  }

  private func assertDocumentRejected(
    _ cases: KeyValuePairs<String, (document: String, code: HarnessExtensionDiagnosticCode)>,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    for (label, rejected) in cases {
      let outcome = parse(rejected.document, expected: "s")
      XCTAssertNil(outcome.body, label, file: file, line: line)
      XCTAssertEqual(
        outcome.diagnostics.map(\.code), [rejected.code], label, file: file, line: line)
    }
  }

  private func assertRejected(
    _ cases: KeyValuePairs<String, (frontmatter: String, code: HarnessExtensionDiagnosticCode)>,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    for (label, rejected) in cases {
      let outcome = parse("---\n\(rejected.frontmatter)\n---\n", expected: "s")
      XCTAssertNil(outcome.body, label, file: file, line: line)
      XCTAssertEqual(
        outcome.diagnostics.map(\.code), [rejected.code], label, file: file, line: line)
    }
  }

  private func parse(
    _ document: String, expected: String, inPlugin: Bool = false
  ) -> HarnessSkillDocumentParser.Outcome {
    HarnessSkillDocumentParser.parse(
      data: Data(document.utf8), expectedLocalName: expected, isPluginScoped: inPlugin)
  }
}
