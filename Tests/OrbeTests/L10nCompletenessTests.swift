import XCTest

@testable import Orbe

final class L10nCompletenessTests: OrbeTestCase {
  func testEveryKeyHasNonEmptyJapaneseAndEnglish() {
    for key in L10nKey.allCases {
      guard let entry = L10n.table[key] else {
        XCTFail("L10n.table に \(key) が無い")
        continue
      }
      XCTAssertFalse(
        entry.ja.trimmingCharacters(in: .whitespaces).isEmpty, "\(key) の ja が空")
      XCTAssertFalse(
        entry.en.trimmingCharacters(in: .whitespaces).isEmpty, "\(key) の en が空")
    }
  }
}
