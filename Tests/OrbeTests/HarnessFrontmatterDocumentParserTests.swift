import Foundation
import XCTest

@testable import Orbe

final class HarnessFrontmatterDocumentParserTests: OrbeTestCase {
  func testFlowCollectionsEndAtTheirOwnClosingBracket() throws {
    try assertValue(
      .collection,
      [
        "入れ子": " [Read, {a: [b]}]",
        "引用符の中の括弧": #" ['a]', "b}"]"#,
        "単一引用符のエスケープ": " ['it''s]']",
        "二重引用符のエスケープ": #" ["a\"]"]"#,
        "引用符の外で連続する単一引用符": " [Bash(git log --format='')]",
        "複数行とコメントの中の括弧": " [ # ]\n  Read\n]",
        "閉じ括弧の後ろのコメント": " [Read] # 注記",
      ])
  }

  func testBlockCollectionsAreReadAsCollections() throws {
    try assertValue(
      .collection,
      [
        "配列": "\n  - a\n  - b",
        "字下げのない配列": "\n- a",
        "マップ": "\n  ja: 説明\n  en: text",
        "コメントと空行の後の配列": " # 注記\n\n  - a",
      ])
    try assertValue(.null, ["値なし": ""])
    try assertValue(.string("一行目 二行目"), ["字下げした複数行の平文スカラー": "\n  一行目\n  二行目"])
  }

  func testMalformedCollectionsReportTheOffendingLine() {
    let cases:
      KeyValuePairs<
        String, (value: String, error: (code: HarnessExtensionDiagnosticCode, line: Int))
      > =
        [
          "閉じ忘れ": (" [a,\n  b", (.invalidSyntax, 3)),
          "括弧の不一致": (" [a,\n  b}", (.invalidSyntax, 4)),
          "余分な閉じ括弧": (" [a]]", (.invalidSyntax, 3)),
          "閉じ括弧の後ろの文字": (" [\n  a\n] b", (.invalidSyntax, 5)),
        ]
    for (label, rejected) in cases {
      XCTAssertThrowsError(try parse("previous: s\nvalue:\(rejected.value)"), label) { error in
        let diagnostic = error as? HarnessExtensionDiagnostic
        XCTAssertEqual(diagnostic?.code, rejected.error.code, label)
        XCTAssertEqual(diagnostic?.line, rejected.error.line, label)
      }
    }
  }

  func testIgnoredKeysAreSkippedWithoutReadingTheirValues() throws {
    let values: KeyValuePairs<String, String> = [
      "行頭で閉じる配列": "[\n  a\n]",
      "行頭で閉じるマップ": "{\n  a: b\n}",
      "閉じ括弧の後ろの文字": "[environment] [version]",
      "閉じ括弧の後ろから次の行へ続く値": "[a] [b\n  c]",
      "コメントに見える文字": "[issue #1]",
      "閉じ忘れ": "[a",
      "括弧の不一致": "[a}",
      "引用符の閉じ忘れ": "['a]",
    ]
    for (label, value) in values {
      let fields = try parse("ignored: \(value)\nvalue: s").fields
      XCTAssertEqual(fields.mapValues(\.value), ["value": .string("s")], label)
    }
  }

  private func assertValue(
    _ expected: HarnessFrontmatterDocumentParser.ScalarValue,
    _ values: KeyValuePairs<String, String>,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    for (label, value) in values {
      let fields = try parse("value:\(value)\nnext: s").fields
      XCTAssertEqual(fields["value"]?.value, expected, label, file: file, line: line)
      XCTAssertEqual(
        fields["next"]?.value, .string("s"), "\(label): 次のキーを読み飛ばさない", file: file, line: line)
    }
  }

  private func parse(_ frontmatter: String) throws -> HarnessFrontmatterDocumentParser.Document {
    try HarnessFrontmatterDocumentParser.parse(
      data: Data("---\n\(frontmatter)\n---\n".utf8), capturedKeys: ["value", "next"])
  }
}
