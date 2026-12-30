import Foundation
import XCTest

@testable import Orbe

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

    let outcome = parse(document, folder: "review")

    XCTAssertEqual(outcome.diagnostics, [])
    XCTAssertEqual(outcome.description, "コードを確認する")
    XCTAssertEqual(outcome.body, "手順")
  }

  func testSettingsOrbeDoesNotApplyAreNotedAndTheSkillStaysUsable() {
    let body = "${CLAUDE_PLUGIN_DATA} と ${CLAUDE_PROJECT_DIR} を使う。"
    let outcome = parse(
      "---\ndescription: d\ndisable-model-invocation: true\n---\n\(body)", inPlugin: true)

    XCTAssertEqual(outcome.body, body)
    XCTAssertEqual(
      outcome.diagnostics.map(\.code),
      [
        .unenforcedRestriction(["disable-model-invocation"]),
        .unsupportedPlaceholder("${CLAUDE_PLUGIN_DATA}"),
        .unsupportedPlaceholder("${CLAUDE_PROJECT_DIR}"),
      ])
    XCTAssertTrue(outcome.diagnostics.allSatisfy { $0.severity == .note })
    XCTAssertEqual(
      parse("---\ndescription: d\ndisable-model-invocation: false\n---\n").diagnostics, [])
  }

  func testMalformedStructureIsRejectedEvenInsideIgnoredKeys() {
    assertRejected([
      "列 0 のタブ": ("name: s\ndescription: d\n\tlicense: x", .tabIndentation),
      "重複キー": ("name: s\ndescription: d\nlicense: a\nlicense: b", .duplicateKey("license")),
      "無視するキーの値の Bidi 制御": (
        "name: s\ndescription: d\nmetadata:\n  x: a\u{202E}b", .forbiddenCharacter
      ),
      "値ありキーに続く列 0 の配列行": ("name: s\ndescription: d\nlicense: x\n- item", .unsupportedSyntax),
      "引用符の閉じ忘れ": ("name: s\ndescription: \"d", .invalidSyntax),
    ])
  }

  func testModelIsReservedOnlyOutsidePlugins() {
    XCTAssertEqual(
      parse("---\nname: model\ndescription: d\n---\n", folder: "model").diagnostics.map(\.code),
      [.reservedSkillName("model")])
    XCTAssertNotNil(
      parse("---\nname: model\ndescription: d\n---\n", folder: "model", inPlugin: true).body)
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
      "引用符の無い値の中のコロン": ("description: 用途: 確認:", "用途: 確認:"),
      "引用符の無い値の続きの行": (
        "description: 一行目\n  license: 続き\n\n  段落 # 注記", "一行目 license: 続き\n段落"
      ),
      "二重引用符の続きの行": (#"description: "一行目\#n  \"続き\": x""#, #"一行目 "続き": x"#),
      "単一引用符の続きの行": ("description:\n  'it''s\n  続き'", "it's 続き"),
    ]
    for (label, scalar) in cases {
      let outcome = parse("---\nname: s\n\(scalar.line)\n---\n")
      XCTAssertEqual(outcome.description, scalar.decoded, label)
    }
  }

  func testDocumentNeedsDashLinesAndAcceptsOnlyLFOrCRLF() {
    let crlf = parse("---\r\nname: s\r\ndescription: d\r\n---\r\n本文\r\n")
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
        parse("---\nname: s\ndescription: d\n\(frontmatter)\n---\n").body, label)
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
      let outcome = parse(rejected.document)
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
      let outcome = parse("---\n\(rejected.frontmatter)\n---\n")
      XCTAssertNil(outcome.body, label, file: file, line: line)
      XCTAssertEqual(
        outcome.diagnostics.map(\.code), [rejected.code], label, file: file, line: line)
    }
  }

  private func parse(
    _ document: String, folder: String = "s", inPlugin: Bool = false
  ) -> HarnessDefinitionDocument {
    HarnessSkillDocumentParser.parse(
      data: Data(document.utf8), fallbackLocalName: folder, isPluginScoped: inPlugin)
  }
}
