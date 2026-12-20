import Foundation
import XCTest

@testable import Orbe

/// `plugin.json`（agent-plugins.org v1.1）の既知項目の受理・未知キーの警告受理・プラグイン全体を不正にする違反を守る。
final class HarnessPluginManifestParserTests: OrbeTestCase {
  func testKnownKeysAreReadAndUnknownKeysOnlyWarn() {
    let json = """
      {
        "$schema": "https://agent-plugins.org/schema/v1.1/plugin.json",
        "name": "review-kit",
        "displayName": " レビュー支援 ",
        "version": "1.2.0",
        "author": { "name": "Orbe", "pronouns": "they" },
        "keywords": ["review", "lint"],
        "extensions": { "other-tool": { "anything": [1, 2] } },
        "futureKey": 1
      }
      """

    let outcome = HarnessPluginManifestParser.parse(
      data: Data(json.utf8), directoryName: "review-kit")

    XCTAssertEqual(outcome.manifest?.name, "review-kit")
    XCTAssertEqual(outcome.manifest?.displayName, "レビュー支援")
    XCTAssertEqual(outcome.manifest?.version, "1.2.0")
    XCTAssertEqual(outcome.manifest?.author?.name, "Orbe")
    XCTAssertEqual(outcome.manifest?.keywords, ["review", "lint"])
    XCTAssertEqual(
      outcome.diagnostics.map(\.code), [.unknownKey("author.pronouns"), .unknownKey("futureKey")])
    XCTAssertTrue(outcome.diagnostics.allSatisfy { $0.severity == .warning })
  }

  func testNameMismatchTypeViolationsAndMalformedDocumentsRejectWholeManifest() {
    let tooManyKeywords = Array(
      repeating: "\"k\"", count: HarnessPluginManifestParser.maxKeywords + 1
    )
    .joined(separator: ",")
    let cases: KeyValuePairs<String, (data: Data, code: HarnessExtensionDiagnosticCode)> = [
      "name 不一致": (
        Data(#"{"name": "other"}"#.utf8), .pluginNameMismatch(expected: "kit", actual: "other")
      ),
      "文字列でない version": (Data(#"{"version": 1}"#.utf8), .typeMismatch(key: "version")),
      "空白だけの description": (Data(#"{"description": "  "}"#.utf8), .emptyValue(key: "description")),
      "オブジェクトでない author": (Data(#"{"author": "Orbe"}"#.utf8), .typeMismatch(key: "author")),
      "keywords 上限超過": (
        Data("{\"keywords\": [\(tooManyKeywords)]}".utf8), .tooManyItems(key: "keywords")
      ),
      "BOM 付き": (Data([0xEF, 0xBB, 0xBF] + Array("{}".utf8)), .bomNotAllowed),
      "最上位が配列": (Data("[]".utf8), .typeMismatch(key: "plugin.json")),
      "JSON 構文エラー": (Data("{".utf8), .invalidJSON),
    ]
    for (label, rejected) in cases {
      let outcome = HarnessPluginManifestParser.parse(data: rejected.data, directoryName: "kit")
      XCTAssertNil(outcome.manifest, label)
      XCTAssertEqual(outcome.diagnostics.map(\.code), [rejected.code], label)
    }
  }
}
