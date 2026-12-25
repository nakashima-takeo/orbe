import XCTest

@testable import Orbe

final class HelpModelTests: OrbeTestCase {
  private let l10n = LocalizationStore(language: .ja)

  private func model() -> HelpModel { HelpModel() }

  func testExactMatchOnly() {
    let m = model()
    m.pressed = ["cmd"]
    m.syncPressedMatch(l10n)
    XCTAssertTrue(m.pressedRowIDs.isEmpty, "⌘ 単独は ⌘⌘ 行にも一致させない")
    XCTAssertNil(m.revealRowID)

    m.pressed = ["cmd", "shift"]
    m.syncPressedMatch(l10n)
    XCTAssertTrue(m.pressedRowIDs.isEmpty)

    m.pressed = ["cmd", "t"]
    m.syncPressedMatch(l10n)
    XCTAssertTrue(m.isTopView, "トップに該当行があればビューは変えない")
    XCTAssertEqual(m.pressedRowIDs, ["top/\(L10nKey.helpCatWorkspaceTabs.rawValue)/⌘T"])
    XCTAssertEqual(m.revealRowID, "top/\(L10nKey.helpCatWorkspaceTabs.rawValue)/⌘T")
  }

  func testUnmodifiedPressKeepsTheSearch() {
    let m = model()
    m.category = .group(.helpCatViewEdit)
    m.query = "タブ"
    m.pressed = ["return"]
    m.syncPressedMatch(l10n)
    XCTAssertTrue(m.pressedRowIDs.isEmpty, "↵ 単独は ↵ の行にも一致させない")
    XCTAssertNil(m.revealRowID)
    XCTAssertEqual(m.query, "タブ")
    XCTAssertEqual(m.category, .group(.helpCatViewEdit))
  }

  func testRightModifiersNormalize() {
    let m = model()
    m.category = .all
    m.pressed = ["rcmd", "rshift", "s"]
    m.syncPressedMatch(l10n)
    XCTAssertEqual(m.pressedRowIDs, ["\(L10nKey.helpCatWorkspaceTabs.rawValue)/⌘⇧S"])
  }

  func testSameComboLightsAllRows() {
    let m = model()
    m.category = .all
    m.pressed = ["cmd", "ud"]
    m.syncPressedMatch(l10n)
    XCTAssertEqual(
      m.pressedRowIDs,
      [
        "\(L10nKey.helpCatViewEdit.rawValue)/⌘↑",
        "\(L10nKey.helpCatViewEdit.rawValue)/⌘↓",
      ])
    XCTAssertEqual(m.revealRowID, "\(L10nKey.helpCatViewEdit.rawValue)/⌘↑")
  }

  func testTopViewAutoRevealsToAll() {
    let m = model()
    m.pressed = ["cmd", "r"]
    m.syncPressedMatch(l10n)
    XCTAssertEqual(m.category, .all)
    XCTAssertEqual(m.pressedRowIDs, ["\(L10nKey.helpCatWorkspaceTabs.rawValue)/⌘R"])
  }

  func testCategoryAutoRevealsToAllKeepingQuery() {
    let m = model()
    m.category = .group(.helpCatGeneral)
    m.pressed = ["cmd", "t"]
    m.syncPressedMatch(l10n)
    XCTAssertEqual(m.category, .all)
    XCTAssertEqual(m.pressedRowIDs, ["\(L10nKey.helpCatWorkspaceTabs.rawValue)/⌘T"])
  }

  func testFiltersClearOnlyWhenHiding() {
    let keep = model()
    keep.category = .all
    keep.query = "タブ"
    keep.pressed = ["cmd", "t"]
    keep.syncPressedMatch(l10n)
    XCTAssertEqual(keep.query, "タブ")
    XCTAssertEqual(keep.pressedRowIDs, ["\(L10nKey.helpCatWorkspaceTabs.rawValue)/⌘T"])

    let clear = model()
    clear.category = .all
    clear.query = "タブ"
    clear.fkey = "t"
    clear.pressed = ["cmd", ","]
    clear.syncPressedMatch(l10n)
    XCTAssertEqual(clear.query, "")
    XCTAssertNil(clear.fkey)
    XCTAssertEqual(clear.pressedRowIDs, ["\(L10nKey.helpCatGeneral.rawValue)/⌘,"])
  }

  func testReleaseClearsHighlightKeepsView() {
    let m = model()
    m.pressed = ["cmd", "r"]
    m.syncPressedMatch(l10n)
    XCTAssertEqual(m.category, .all)

    m.pressed = []
    m.syncPressedMatch(l10n)
    XCTAssertTrue(m.pressedRowIDs.isEmpty)
    XCTAssertNil(m.revealRowID)
    XCTAssertEqual(m.category, .all)
  }
}
