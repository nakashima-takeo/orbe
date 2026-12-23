import XCTest

@testable import Orbe

/// 検索の欄の件数の出し方と更新の規則（`SearchBarModel`）。端末のスクロールバック検索のバーとエディターのファイル内検索の欄が、
/// 同じ規則を使う。位置があれば「位置/総数」、位置が無ければエディターは「?/総数」・端末は件数の文（「3 件」の形）、上限で
/// 打ち切れば総数に「+」、一致が無ければ「一致なし」、件数が未確定か検索語が空なら件数を出さない。
///
/// 壊れると何が起きるか。件数が出ない・位置が出ない。上限で打ち切ったのに全部の件数に見える。一致が無いのに「0 件」と出て
/// 赤くならない、件数が未確定なのに赤い「一致なし」が出る、または検索語を消した後も前の件数が残る。端末とエディターの一方だけを
/// 直したつもりで、もう一方の件数が変わる。
@MainActor
final class SearchBarModelTests: OrbeTestCase {
  private let l10n = LocalizationStore(language: .ja)

  /// 検索語を入れた欄の状態（`unknownPosition` は、位置が無いとき「?」を出すか。エディターは出し、端末は出さない）。
  private func model(unknownPosition: Bool = false) -> SearchBarModel {
    let model = SearchBarModel()
    model.needle = "a"
    model.showsUnknownPosition = unknownPosition
    return model
  }

  /// 位置があれば「位置/総数」で、上限で打ち切れば総数に「+」が付く。
  func testWithAPositionTheCountIsPositionOverTotal() {
    let model = model()

    model.updateCount(selected: 2, total: 3)
    XCTAssertEqual(model.countText(l10n), "2/3")
    model.updateCount(selected: 2, total: 3, limited: true)
    XCTAssertEqual(model.countText(l10n), "2/3+", "打ち切り")
  }

  /// 位置（今の一致の番号）が無ければ、エディターは「?/総数」を、端末は件数の文（「3 件」の形）を出す。上限で打ち切れば、
  /// どちらも総数に「+」が付く。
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

  /// 総数が 0 なら「一致なし」。総数が無ければ未確定で、件数を出さない。検索語が空なら、総数が届いても件数を出さない。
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

  /// 端末の検索語を変えると、libghostty は前の検索を止めた合図（総数 0 と位置なし）を先に送る。2 つは別々に届き、間に描画が
  /// 挟まりうるので、総数 0 だけが届いた時点でも「一致なし」を出さない。合図の後は件数を出さず、新しい検索語の総数として 0 が
  /// 届いてから「一致なし」を出す。大文字小文字だけの変更では何も送らないので、出ている件数を保つ。
  func testTheTerminalReadsTheStopOfThePreviousSearchAsUnknownNotAsNoMatch() throws {
    let terminal = SurfaceView(frame: .zero, cwd: "/tmp")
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
