import Foundation
import XCTest

@testable import Orbe

final class HarnessAgentDocumentParserTests: OrbeTestCase {
  private struct Rejection {
    let frontmatter: String
    let code: HarnessExtensionDiagnosticCode
    var line: Int? = 3
    var localName = "file"
    var collisionKey: String?
  }

  func testRejectedDocumentsReportTheLineAndCollideOnlyWhenTheNameIsSettled() {
    let cases: KeyValuePairs<String, Rejection> = [
      "文字列でない name": .init(
        frontmatter: "description: d\nname: [a]", code: .typeMismatch(key: "name")),
      "禁止文字を含む name": .init(
        frontmatter: #"description: d\#nname: "a\u202Eb""#, code: .forbiddenCharacter),
      "空白だけの name": .init(
        frontmatter: "description: d\nname: ' '", code: .emptyValue(key: "name")),
      "規約外の name": .init(
        frontmatter: "description: d\nname: Upper", code: .invalidAgentName("Upper"),
        localName: "Upper"),
      "構文エラー": .init(frontmatter: "name: check\ndescription: []]", code: .invalidSyntax),
      "description の欠落": .init(
        frontmatter: "name: check", code: .missingRequiredKey("description"), line: nil,
        localName: "check", collisionKey: "check"),
      "空白だけの description": .init(
        frontmatter: "name: check\ndescription: ' '", code: .emptyValue(key: "description"),
        localName: "check", collisionKey: "check"),
      "ブロック形式の配列の description": .init(
        frontmatter: "name: check\ndescription:\n  - d", code: .typeMismatch(key: "description"),
        localName: "check", collisionKey: "check"),
    ]
    for (label, rejected) in cases {
      let outcome = HarnessAgentDocumentParser.parse(
        data: Data("---\n\(rejected.frontmatter)\n---\n本文\n".utf8), fallbackLocalName: "file")
      XCTAssertEqual(outcome.diagnostics.map(\.code), [rejected.code], label)
      XCTAssertEqual(outcome.diagnostics.map(\.line), [rejected.line], label)
      XCTAssertEqual(outcome.localName, rejected.localName, label)
      XCTAssertEqual(outcome.collisionKey, rejected.collisionKey, label)
      XCTAssertNil(outcome.description, label)
      XCTAssertNil(outcome.instructions, label)
    }
  }

  func testFileNameOutsideTheConventionIsRejectedWithoutALine() {
    let outcome = HarnessAgentDocumentParser.parse(
      data: Data("---\ndescription: d\n---\n".utf8), fallbackLocalName: "Upper")

    XCTAssertEqual(outcome.diagnostics.map(\.code), [.invalidAgentName("Upper")])
    XCTAssertEqual(outcome.diagnostics.map(\.line), [nil], "ファイル名の違反に frontmatter の行を示さない")
    XCTAssertEqual(outcome.localName, "Upper")
    XCTAssertNil(outcome.collisionKey)
  }
}
