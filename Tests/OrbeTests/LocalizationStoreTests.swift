import XCTest

@testable import Orbe

final class LocalizationStoreTests: OrbeTestCase {

  private func store(_ language: Language) -> LocalizationStore {
    LocalizationStore(language: language)
  }

  func testEnglishPluralSwitchesOnCountOne() {
    let s = store(.en)
    XCTAssertEqual(
      s.plural(1, one: .searchMatchesOne, other: .searchMatchesOther), "1 match",
      "count==1 は one（単数形）")
    XCTAssertEqual(
      s.plural(0, one: .searchMatchesOne, other: .searchMatchesOther), "0 matches",
      "count==0 は other（英語は 0 も複数扱い）")
    XCTAssertEqual(
      s.plural(2, one: .searchMatchesOne, other: .searchMatchesOther), "2 matches",
      "count>1 は other")
  }

  func testFormatPlacesArgPerLanguageWordOrder() {
    XCTAssertEqual(store(.ja).format(.worktreePaletteBasePickEnter, "main"), "main をベースにする")
    XCTAssertEqual(store(.en).format(.worktreePaletteBasePickEnter, "main"), "Use main as the base")
  }
}
