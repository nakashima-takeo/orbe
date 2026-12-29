import AppKit
import XCTest

@testable import Orbe

final class LanguageGateTests: OrbeTestCase {

  func testReturningUserSkipsLanguageSelect() {
    AppStatePersistence.save(AppStateFile(preferredLanguage: "en"))
    let wc = WindowController()
    XCTAssertNil(wc.model.languageSelect, "確定済みなら言語画面を出さない")
  }

  func testConfirmPersistsAndAppliesLanguage() throws {
    let wc = WindowController()
    let gate = try XCTUnwrap(wc.model.languageSelect)
    gate.selected = try XCTUnwrap(Language.allCases.firstIndex(of: .en))
    gate.activate()

    XCTAssertEqual(
      AppStatePersistence.load()?.preferredLanguage, "en", "確定言語が永続化される")
    XCTAssertEqual(wc.localization.language, .en, "現在言語ストアへ反映される")
    XCTAssertNil(wc.model.languageSelect, "確定後は言語画面を下げる")
  }
}
