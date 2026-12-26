import XCTest

@testable import Orbe

@MainActor
final class SearchBarModelTests: OrbeTestCase {
  private let l10n = LocalizationStore(language: .ja)

  private func model(unknownPosition: Bool = false) -> SearchBarModel {
    let model = SearchBarModel()
    model.needle = "a"
    model.showsUnknownPosition = unknownPosition
    return model
  }

  func testWithAPositionTheCountIsPositionOverTotal() {
    let model = model()

    model.updateCount(selected: 2, total: 3)
    XCTAssertEqual(model.countText(l10n), "2/3")
    model.updateCount(selected: 2, total: 3, limited: true)
    XCTAssertEqual(model.countText(l10n), "2/3+", "打ち切り")
  }

  func testWithoutAPositionTheEditorShowsAQuestionMarkAndTheTerminalTheCount() {
    let editor = model(unknownPosition: true)
    let terminal = model()

    editor.updateCount(selected: nil, total: 3)
    terminal.updateCount(selected: nil, total: 3)
    XCTAssertEqual(editor.countText(l10n), "?/3", "エディター")
    XCTAssertEqual(
      terminal.countText(l10n), l10n.plural(3, one: .searchMatchesOne, other: .searchMatchesOther),
      "端末")

    editor.updateCount(selected: nil, total: 3, limited: true)
    terminal.updateCount(selected: nil, total: 3, limited: true)
    XCTAssertEqual(editor.countText(l10n), "?/3+", "エディターの打ち切り")
    XCTAssertEqual(terminal.countText(l10n), "3+", "端末の打ち切り")
  }

  func testNoMatchSaysSoAndAnUnknownTotalOrEmptyNeedleShowsNoCount() {
    let model = model()

    model.updateCount(selected: nil, total: 0)
    XCTAssertEqual(model.countText(l10n), l10n.string(.searchNoMatch))
    XCTAssertTrue(model.countIsNoMatch, "一致なしは警告の色")
    model.updateCount(selected: nil, total: nil)
    XCTAssertNil(model.countText(l10n), "総数が無ければ出さない")
    XCTAssertFalse(model.countIsNoMatch, "未確定は警告の色にしない")

    model.needle = ""
    model.updateCount(selected: 1, total: 3)
    XCTAssertNil(model.countText(l10n), "検索語が空なら出さない")
    XCTAssertFalse(model.countIsNoMatch)
  }

  func testTheTerminalReadsTheStopOfThePreviousSearchAsUnknownNotAsNoMatch() throws {
    let terminal = SurfaceView(frame: .zero, terminal: SurfaceTerminal())
    terminal.showSearch()
    let bar = try XCTUnwrap(terminal.searchBar)
    let model = bar.rootView.model
    model.needle = "e"
    terminal.updateSearchTotal(3)

    bar.onNeedleChange?("E")
    terminal.updateSearchSelected(1)
    let count = try XCTUnwrap(model.countText(l10n), "大文字小文字だけの変更で件数が消えた")
    XCTAssertTrue(count.hasSuffix("/3"), "大文字小文字だけの変更の後に次へ進む: \(count)")

    terminal.updateSearchTotal(0)
    XCTAssertFalse(model.countIsNoMatch, "前の検索を止めた合図のうち、総数 0 だけが届いた時点")
    terminal.updateSearchSelected(nil)
    XCTAssertNil(model.countText(l10n), "前の検索を止めた合図の後は出さない")
    XCTAssertFalse(model.countIsNoMatch, "前の検索を止めた合図は警告の色にしない")

    terminal.updateSearchTotal(0)
    XCTAssertEqual(model.countText(l10n), l10n.string(.searchNoMatch), "新しい検索語の総数が 0")
    XCTAssertTrue(model.countIsNoMatch)

    terminal.updateSearchTotal(0)
    terminal.updateSearchSelected(nil)
    XCTAssertNil(model.countText(l10n), "0 件だった検索を止めた合図の後も出さない")
  }
}
