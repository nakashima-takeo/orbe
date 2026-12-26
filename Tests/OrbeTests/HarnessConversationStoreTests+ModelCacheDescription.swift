import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessConversationStoreTests {
  func testModelCacheRoundTripsDescriptionAndLoadsLegacyV5RowsWithoutDescriptionKey() throws {
    let described = HarnessModelChoice(
      configId: "model", currentValue: "default",
      options: [
        HarnessACPSelectOption(
          value: "default", name: "Default", description: "Opus 4.6 · Most capable"),
        HarnessACPSelectOption(value: "claude-sonnet-4-6", name: "Sonnet 4.6", description: nil),
      ])
    do {
      let store = openStore()
      XCTAssertTrue(store.updateModelCache(kind: .claude, choice: described, at: Self.baseTime))
      store.close()
    }
    try replaceWithV5Database()
    do {
      let raw = try rawDatabase()
      try raw.run(
        """
        INSERT INTO model_caches (kind, config_id, current_value, options_json, updated_at)
        VALUES ('codex', 'model', 'default', '[{"value":"default","name":"Default"}]', 1800000000000)
        """,
        [])
    }

    var faults: [String] = []
    let reopened = openStore(onFault: { faults.append($0) })
    defer { reopened.close() }
    XCTAssertTrue(reopened.isAvailable)
    XCTAssertEqual(faults, [])
    XCTAssertEqual(try quarantinedNames(), [])
    XCTAssertEqual(reopened.modelChoice(for: .claude), described)
    XCTAssertEqual(
      reopened.modelChoice(for: .codex),
      HarnessModelChoice(
        configId: "model", currentValue: "default",
        options: [HarnessACPSelectOption(value: "default", name: "Default", description: nil)]),
      "description キーの無い旧 v5 キャッシュも破損扱いせず後方互換復元する")
  }
}
