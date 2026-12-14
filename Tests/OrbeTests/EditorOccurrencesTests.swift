import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 出現の強調——キャレットの語の出現（50ms 後・打鍵で消え次の移動で出直す・焦点で出入り）と、選択文字列の他の出現
/// （選択の変化で即時・ファイル内検索と重ならない）。どちらも強調の地として面へ押し、本文に地として出る（俯瞰の印は面が同じ
/// 地から描く）。時間は差し替えた時計で進め、出現を探す裏の仕事は追いつくのを待つ。
///
/// 壊れると何が起きるか。打鍵のたびに語の地が点滅する。キャレットを動かしても出ない、端末へ移っても残る。選択の出現が
/// 検索の一致と二重に出る。本文を直した後に古い位置に地が残る。
@MainActor
final class EditorOccurrencesTests: OrbeTestCase {
  final class Clock {
    var word: (() -> Void)?
    var wordDelays: [TimeInterval] = []
  }

  struct Hosted {
    let tab: WorkspaceTab
    let pane: EditorPaneView
    let document: EditorDocument
    let window: NSWindow
  }

  /// 時計を差し替えて、テキスト面に焦点を置いた pane（暗い外観の窓に載せる）。本文は語の外（行頭の空白）から始める
  /// ——焦点が入ると先頭のキャレットで語の出現を取りに行くので、語の上から始めるとその語の地が残る。
  func host(_ text: String, clock: Clock) throws -> Hosted {
    let tab = WorkspaceTab.alone(
      cwd: TestScratch.caseDir.path,
      editorSurfaces: EditorSurfaces(queriesRoot: nil))
    let pane = tab.group.view.editor
    let window = hostEditor(tab, width: 700, height: 400)
    window.appearance = NSAppearance(named: .darkAqua)
    let file = try caseFile("o-\(UUID().uuidString).txt", text)
    let hosted = Hosted(
      tab: tab, pane: pane, document: try tab.group.editor.open(file, as: .pinned), window: window)
    pane.layoutSubtreeIfNeeded()
    pumpMain(until: { hosted.document.surface.viewport.visibleLines > 0 }, "viewport が出る")
    let occurrences = hosted.pane.occurrences
    let document = hosted.document
    occurrences.wordDelay.schedule = { delay, fire in
      clock.wordDelays.append(delay)
      clock.word = {
        fire()
        XCTAssertTrue(document.waitUntilCaughtUp())
      }
    }
    hosted.window.makeFirstResponder(hosted.document.surface.placeView)
    pumpMain(until: { clock.word != nil }, "焦点が入ると語の出現を取りに行く")
    clock.word?()
    clock.word = nil
    return hosted
  }

  func caret(_ hosted: Hosted, _ location: Int) {
    hosted.document.surface.selectedRange = NSRange(location: location, length: 0)
  }

  /// 本文の行 `row`（0 始まり）・桁 `column` のセルの上端寄り（字の上の、地だけがある所。pane の座標）。
  func groundPoint(_ hosted: Hosted, row: Int, column: Int) -> NSPoint {
    let style = EditorStyle.make()
    let surface = hosted.document.surface.placeView
    let origin = hosted.pane.convert(surface.bounds, from: surface).origin
    let cell = (" " as NSString).size(withAttributes: [.font: style.font]).width
    return NSPoint(
      x: origin.x + style.gutterWidth + style.marks.gutterWidth + (CGFloat(column) + 0.5) * cell,
      y: origin.y + style.topInset + CGFloat(row) * style.lineHeight + 1)
  }

  func groundColor(_ probe: PaneProbe, _ point: NSPoint) throws -> [Int] {
    try probe.rgb(point.x, y: point.y)
  }

  /// 語の出現は 50ms 後に本文の地として出る。
  func testWordOccurrencesAppearAfterFiftyMilliseconds() throws {
    let clock = Clock()
    let text = " let foo = 1\nfoo + foobar\nbar(foo)\n"
    let hosted = try host(text, clock: clock)
    let pane = hosted.pane
    let occurrences = pane.occurrences
    caret(hosted, 6)
    XCTAssertEqual(occurrences.wordOccurrences, [], "すぐには出ない")
    XCTAssertEqual(clock.wordDelays.last, 0.05)
    let occurrence = groundPoint(hosted, row: 1, column: 1)
    let plain = groundPoint(hosted, row: 1, column: 4)
    XCTAssertTrue(
      PaneProbe.same(
        try groundColor(PaneProbe(pane), occurrence), try groundColor(PaneProbe(pane), plain)),
      "前提: 出る前は地のまま")
    try XCTUnwrap(clock.word)()
    let expected = [
      NSRange(location: 5, length: 3), NSRange(location: 13, length: 3),
      NSRange(location: 30, length: 3),
    ]
    XCTAssertEqual(occurrences.wordOccurrences, expected, "大小区別・語の境界つき（foobar は含まない）")
    _ = try probe(pane) {
      try !PaneProbe.same(self.groundColor($0, occurrence), self.groundColor($0, plain))
    }
  }

  /// キャレットが出ている範囲の中を動く間は取り直さない。語の外へ出れば消える。
  func testMovingInsideTheHighlightedWordDoesNotRequery() throws {
    let clock = Clock()
    let hosted = try host(" foo foo\nbar\n", clock: clock)
    caret(hosted, 2)
    try XCTUnwrap(clock.word)()
    clock.word = nil
    caret(hosted, 3)
    XCTAssertNil(clock.word, "同じ語の中の移動では取り直さない")
    caret(hosted, 10)
    XCTAssertEqual(hosted.pane.occurrences.wordOccurrences.count, 2, "取り直すまでは前の地が残る")
    try XCTUnwrap(clock.word)()
    XCTAssertEqual(hosted.pane.occurrences.wordOccurrences, [NSRange(location: 9, length: 3)])
  }

  /// 打鍵で消え、打鍵に伴うキャレットの移動では出ない。次の明示的な移動で出直す。
  func testTypingClearsAndOnlyAnExplicitMoveBringsThemBack() throws {
    let clock = Clock()
    let hosted = try host(" foo foo\n", clock: clock)
    let occurrences = hosted.pane.occurrences
    caret(hosted, 2)
    try XCTUnwrap(clock.word)()
    XCTAssertEqual(occurrences.wordOccurrences.count, 2)
    clock.word = nil
    hosted.document.surface.placeView.keyDown(with: .key("x", []))
    XCTAssertEqual(occurrences.wordOccurrences, [], "打鍵で消える")
    XCTAssertNil(clock.word, "打鍵に伴うキャレットの移動では出直さない")
    nextTurn()
    XCTAssertNil(clock.word, "打鍵に続く main のキューの仕事が走り終えても、打鍵に伴うキャレットの移動では出直さない")
    caret(hosted, 7)
    try XCTUnwrap(clock.word)()
    XCTAssertEqual(occurrences.wordOccurrences.count, 1, "明示的な移動で出直す（fxoo は別の語）")
  }

  /// 焦点が本文とファイル内検索の欄の外へ出ると消え、戻るとキャレットを動かさなくても出直す。欄へ移っても消えない。
  func testFocusLeavingTheFaceClearsAndReturningBringsThemBack() throws {
    let clock = Clock()
    let hosted = try host(" foo foo\n", clock: clock)
    let pane = hosted.pane
    caret(hosted, 2)
    try XCTUnwrap(clock.word)()
    XCTAssertEqual(pane.occurrences.wordOccurrences.count, 2)

    pane.showSearch()
    catchUp(hosted.document)
    XCTAssertNotNil(pane.findField.model)
    pumpMain(
      until: { (hosted.window.firstResponder as? NSView)?.isDescendant(of: pane.barHost) == true },
      "欄へ")
    nextTurn()
    XCTAssertEqual(pane.occurrences.wordOccurrences.count, 2, "ファイル内検索の欄へ移っても消えない")
    pane.closeSearch()
    catchUp(hosted.document)

    let outside = NSTextField(frame: .zero)
    hosted.tab.group.view.addSubview(outside)
    hosted.window.makeFirstResponder(outside)
    nextTurn()
    XCTAssertTrue(
      pane.occurrences.wordOccurrences.isEmpty,
      "語の出現は、面の外へ出れば、焦点が移った後の main のキューの仕事で消える。これが待たずに成り立たなくなれば、このテストと "
        + "testFocusLeavingFromTheFindFieldClears が、ファイル内検索の欄にいる間は残ることを確かめる時点も成り立たない")
    clock.word = nil
    hosted.window.makeFirstResponder(hosted.document.surface.placeView)
    pumpMain(until: { clock.word != nil }, "戻れば取りに行く")
    try XCTUnwrap(clock.word)()
    XCTAssertEqual(pane.occurrences.wordOccurrences.count, 2, "キャレットを動かさなくても出直す")
  }

  /// ファイル内検索の欄から、本文と欄の外へ焦点が移っても消える（テキスト面の焦点は変わらない経路）。
  func testFocusLeavingFromTheFindFieldClears() throws {
    let clock = Clock()
    let hosted = try host(" foo foo\n", clock: clock)
    let pane = hosted.pane
    caret(hosted, 2)
    try XCTUnwrap(clock.word)()
    pane.showSearch()
    catchUp(hosted.document)
    XCTAssertNotNil(pane.findField.model)
    pumpMain(
      until: { (hosted.window.firstResponder as? NSView)?.isDescendant(of: pane.barHost) == true },
      "欄へ")
    nextTurn()
    XCTAssertEqual(pane.occurrences.wordOccurrences.count, 2, "前提: 欄にいる間は残る")
    let outside = NSTextField(frame: .zero)
    hosted.tab.group.view.addSubview(outside)
    hosted.window.makeFirstResponder(outside)
    pumpMain(until: { pane.occurrences.wordOccurrences.isEmpty }, "欄から外へ出れば消える")
    XCTAssertNotNil(pane.findField.model, "欄は出たまま")
  }

  /// 選択文字列の他の出現は即時に本文へ出る。選択が語をはみ出すと語の出現は出ない。
  func testSelectionOccurrencesShowImmediatelyInTheTextOnly() throws {
    let clock = Clock()
    let hosted = try host(" a.b x a.b y A.B\n", clock: clock)
    let pane = hosted.pane
    let occurrence = groundPoint(hosted, row: 0, column: 8)
    let plain = groundPoint(hosted, row: 0, column: 5)
    hosted.document.surface.selectedRange = NSRange(location: 1, length: 3)
    catchUp(hosted.document)
    XCTAssertEqual(
      pane.occurrences.selectionOccurrences,
      [NSRange(location: 7, length: 3), NSRange(location: 13, length: 3)], "大小無視・自身は除く")
    _ = try probe(pane) {
      try !PaneProbe.same(self.groundColor($0, occurrence), self.groundColor($0, plain))
    }
    clock.word?()
    XCTAssertEqual(pane.occurrences.wordOccurrences, [], "選択が語をはみ出すと語の出現は出ない")
    hosted.document.surface.selectedRange = NSRange(location: 0, length: 0)
    XCTAssertEqual(pane.occurrences.selectionOccurrences, [], "選択が空なら出ない")
    _ = try probe(pane) {
      try PaneProbe.same(self.groundColor($0, occurrence), self.groundColor($0, plain))
    }
  }

  /// 本文を変える操作は本文の変化の後に選択の変化を伴うので、選択文字列の出現はそこで取り直される（undo で選択が
  /// 戻ればすぐ出る）。
  func testSelectionOccurrencesFollowTheSelectionThatComesWithAnEdit() throws {
    let clock = Clock()
    let hosted = try host(" ab ab ab\n", clock: clock)
    let pane = hosted.pane
    let responder = hosted.document.surface.placeView
    hosted.document.surface.selectedRange = NSRange(location: 1, length: 2)
    catchUp(hosted.document)
    XCTAssertEqual(pane.occurrences.selectionOccurrences.count, 2)
    responder.keyDown(with: .key("x", []))
    XCTAssertEqual(pane.occurrences.selectionOccurrences, [], "選択が消えれば消える")
    responder.undoManager?.undo()
    catchUp(hosted.document)
    XCTAssertEqual(hosted.document.surface.selectedRange, NSRange(location: 1, length: 2))
    XCTAssertEqual(pane.occurrences.selectionOccurrences.count, 2, "戻った選択で即座に取り直す")
    responder.perform(#selector(NSResponder.uppercaseWord(_:)), with: nil)
    catchUp(hosted.document)
    XCTAssertEqual(bodyText(hosted.document), " AB ab ab\n")
    XCTAssertEqual(
      pane.occurrences.selectionOccurrences,
      [NSRange(location: 4, length: 2), NSRange(location: 7, length: 2)], "大文字化の後の選択で取り直す")
  }

  /// カーソルが複数でも、全選択が同じ文字列（大小無視）ならその他の出現を出し、どの選択とも同じ区間の出現は除く。選択が
  /// ばらばらなら出さない。⌘D が語から続いている間は、⌘D と同じ語の規則（大小区別・語の境）で出す。
  func testSelectionOccurrencesFollowEveryCursorAndTheContinuingSearch() throws {
    let clock = Clock()
    let hosted = try host(" ab ab AB abc\n", clock: clock)
    let pane = hosted.pane
    let responder = hosted.document.surface.placeView
    let next = NSSelectorFromString("addSelectionToNextFindMatch:")
    hosted.document.surface.selectedRange = NSRange(location: 1, length: 2)
    responder.perform(next, with: nil)
    catchUp(hosted.document)
    XCTAssertEqual(hosted.document.surface.cursorSelections.count, 2, "前提")
    XCTAssertEqual(
      pane.occurrences.selectionOccurrences,
      [NSRange(location: 7, length: 2), NSRange(location: 10, length: 2)], "⌘F の規則・選択は除く")

    hosted.document.surface.selectedRange = NSRange(location: 2, length: 0)
    responder.perform(next, with: nil)
    catchUp(hosted.document)
    XCTAssertEqual(hosted.document.surface.cursorSelections, [NSRange(location: 1, length: 2)])
    XCTAssertEqual(
      pane.occurrences.selectionOccurrences, [NSRange(location: 4, length: 2)],
      "語から続く ⌘D の間は語の規則（AB と abc の ab は出ない）")

    hosted.document.surface.selectedRange = NSRange(location: 1, length: 2)
    responder.perform(NSSelectorFromString("insertCursorBelow:"), with: nil)
    catchUp(hosted.document)
    XCTAssertEqual(pane.occurrences.selectionOccurrences, [], "空の選択があれば出さない")
  }

  /// キャレットを動かして 50ms の予約が残っている間に打つと、その予約は出ない（打鍵で消えた地を古い予約が出し直さない）。
  func testTypingCancelsAPendingWordQuery() throws {
    let clock = Clock()
    let hosted = try host(" foo foo\n", clock: clock)
    var pending: [() -> Void] = []
    hosted.pane.occurrences.wordDelay.schedule = { _, fire in pending.append(fire) }
    caret(hosted, 2)
    XCTAssertEqual(pending.count, 1, "前提: 予約がある")
    hosted.document.surface.placeView.keyDown(with: .key("x", []))
    for fire in pending { fire() }
    catchUp(hosted.document)
    XCTAssertEqual(hosted.pane.occurrences.wordOccurrences, [], "古い予約は何もしない")
  }

  /// ファイル内検索が同じ文字列を探している間は、選択文字列の出現を出さない（検索の一致と二重にしない）。
  func testSelectionOccurrencesStepAsideForTheFindField() throws {
    let clock = Clock()
    let hosted = try host(" ab ab ab\n", clock: clock)
    let pane = hosted.pane
    pane.showSearch()
    catchUp(hosted.document)
    pane.search.setNeedle("ab")
    catchUp(hosted.document)
    XCTAssertEqual(hosted.document.surface.selectedRange.length, 2, "前提: 現在の一致が選択される")
    XCTAssertEqual(pane.occurrences.selectionOccurrences, [], "同じ文字列を検索中は出ない")
    pane.closeSearch()
    catchUp(hosted.document)
    XCTAssertEqual(pane.occurrences.selectionOccurrences.count, 2, "欄を閉じれば出る")
  }

  /// 語の出現を頼んだ後、結果が届く前に打鍵で消した問いの結果は、届いても出さない（打鍵のたびに地が点滅しない）。
  func testAWordQueryAnsweredAfterTypingDoesNotShow() throws {
    let clock = Clock()
    let hosted = try host(" foo foo\n", clock: clock)
    var ask: (() -> Void)?
    hosted.pane.occurrences.wordDelay.schedule = { _, fire in ask = fire }
    caret(hosted, 2)
    try XCTUnwrap(ask)()
    hosted.document.surface.placeView.keyDown(with: .key("x", []))
    catchUp(hosted.document)
    XCTAssertEqual(hosted.pane.occurrences.wordOccurrences, [], "打鍵で取り消した問いの結果は出さない")
  }

  /// 選択文字列の出現を頼んだ後、結果が届く前に選択を畳めば、届いた結果は出さない。
  func testASelectionQueryAnsweredAfterCollapsingDoesNotShow() throws {
    let clock = Clock()
    let hosted = try host(" ab ab ab\n", clock: clock)
    hosted.document.surface.selectedRange = NSRange(location: 1, length: 2)
    hosted.document.surface.selectedRange = NSRange(location: 0, length: 0)
    catchUp(hosted.document)
    XCTAssertEqual(hosted.pane.occurrences.selectionOccurrences, [], "畳んだ選択の出現は戻らない")
  }

  /// 語 A の出現が出ている間に語 B へ動き、B を頼んでから結果が届く前に A の中へ戻ると、遅れて届いた B の出現は出さず、
  /// A の出現が残る。
  func testMovingBackBeforeTheAnswerArrivesKeepsTheCurrentWord() throws {
    let clock = Clock()
    let hosted = try host(" foo bar foo\n", clock: clock)
    let occurrences = hosted.pane.occurrences
    caret(hosted, 2)
    try XCTUnwrap(clock.word)()
    let foo = [NSRange(location: 1, length: 3), NSRange(location: 9, length: 3)]
    XCTAssertEqual(occurrences.wordOccurrences, foo, "前提: foo の出現")
    var ask: (() -> Void)?
    occurrences.wordDelay.schedule = { _, fire in ask = fire }
    caret(hosted, 6)
    try XCTUnwrap(ask)()
    caret(hosted, 2)
    catchUp(hosted.document)
    XCTAssertEqual(occurrences.wordOccurrences, foo, "遅れて届いた bar の出現は出さない")
  }
}
