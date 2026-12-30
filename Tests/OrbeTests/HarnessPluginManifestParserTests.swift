import Foundation
import XCTest

@testable import Orbe

final class HarnessPluginManifestParserTests: OrbeTestCase {
  func testKnownKeysAreReadAndUnknownKeysAreNoted() {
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

    let outcome = parse(Data(json.utf8))

    XCTAssertEqual(outcome.manifest?.name, "review-kit")
    XCTAssertEqual(outcome.manifest?.displayName, "レビュー支援")
    XCTAssertEqual(outcome.manifest?.version, "1.2.0")
    XCTAssertEqual(outcome.manifest?.author?.name, "Orbe")
    XCTAssertEqual(outcome.manifest?.keywords, ["review", "lint"])
    XCTAssertEqual(
      outcome.diagnostics.map(\.code), [.unknownKey("author.pronouns"), .unknownKey("futureKey")])
    XCTAssertTrue(outcome.diagnostics.allSatisfy { $0.severity == .note })
  }

  func testInvalidDisplayFieldsAreDroppedWithoutRejectingTheManifest() {
    let tooManyKeywords = Array(
      repeating: "\"k\"", count: HarnessPluginManifestParser.maxKeywords + 1
    )
    .joined(separator: ",")
    let cases: KeyValuePairs<String, (field: String, code: HarnessExtensionDiagnosticCode)> = [
      "文字列でない version": (#""version": 1"#, .typeMismatch(key: "version")),
      "空白だけの description": (#""description": "  ""#, .emptyValue(key: "description")),
      "文字列でもオブジェクトでもない author": (#""author": 1"#, .typeMismatch(key: "author")),
      "keywords 上限超過": ("\"keywords\": [\(tooManyKeywords)]", .tooManyItems(key: "keywords")),
    ]
    for (label, invalid) in cases {
      let outcome = parse(Data("{\"license\": \"MIT\", \(invalid.field)}".utf8))
      XCTAssertEqual(outcome.manifest, HarnessPluginManifest(license: "MIT"), label)
      XCTAssertEqual(outcome.diagnostics.map(\.code), [invalid.code], label)
      XCTAssertEqual(outcome.diagnostics.map(\.severity), [.warning], label)
    }
  }

  func testMalformedDocumentsRejectWholeManifest() {
    let cases: KeyValuePairs<String, (data: Data, code: HarnessExtensionDiagnosticCode)> = [
      "BOM 付き": (Data([0xEF, 0xBB, 0xBF] + Array("{}".utf8)), .bomNotAllowed),
      "最上位が配列": (Data("[]".utf8), .typeMismatch(key: "plugin.json")),
      "JSON 構文エラー": (Data("{".utf8), .invalidJSON),
    ]
    for (label, rejected) in cases {
      let outcome = parse(rejected.data)
      XCTAssertNil(outcome.manifest, label)
      XCTAssertEqual(outcome.diagnostics.map(\.code), [rejected.code], label)
    }
  }

  private func parse(_ data: Data) -> HarnessPluginManifestParser.Outcome {
    HarnessPluginManifestParser.parse(data: data, path: "plugin.json")
  }
}
