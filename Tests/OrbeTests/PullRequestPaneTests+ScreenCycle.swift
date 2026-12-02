import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 循環のキー——Tab・⇧Tab は、字を打つ場の外では画面を Changes → PR → Files の順（⇧Tab は逆順）に切り替え、字を打つ場では
/// フォーカスの受け手への入力になる。⌃Tab・⌃⇧Tab は字を打つ場からでも切り替える。循環の途中（循環のキーで画面を切り替えた直後）は、
/// 着いた先が本文でも Tab で切り替え続ける。変換中は切り替えない。切り替えた後に押し続けて届くキーリピートは捨てる。
/// イベントモニターはテストではイベントが通らないので、キーは循環のキーの処理へ直に渡し、イベントモニターが循環の途中を解く働きは、
/// 状態を直接書き込んで代用する。
///
/// 壊れると何が起きるか: 一覧から Tab で画面を回せない。入力欄や本文で Tab を押すと画面が切り替わり、字下げできない。Tab を
/// 続けて押すと、着いた Files の本文が字下げされて未保存になる。変換中の Tab で画面が切り替わって変換が壊れる。押し続けると画面が
/// 次々に送られる。
extension PullRequestPaneTests {
  private var tab: NSEvent { .key("\t", []) }
  private var shiftTab: NSEvent { .key("\u{19}", .shift) }
  private var controlTab: NSEvent { .key("\t", .control) }

  /// 一覧にフォーカスがあれば、Tab で 3 つの画面を順に回り、⇧Tab で逆に回る。押し続けて届くキーリピートは捨てる。
  func testTabCyclesTheScreensFromTheListAndShiftTabReverses() throws {
    let hosted = host(try registeredRoot())
    shownWithRows(hosted)
    let pane = hosted.pane
    pumpMain(until: { hosted.window.firstResponder === hosted.list }, "前提: 一覧にフォーカス")

    XCTAssertTrue(pane.handleCycleKey(tab))
    XCTAssertEqual(pane.group?.editor.screen, .files, "PR の次は Files")
    XCTAssertTrue(pane.keyRepeatIsSwallowed(.key("\t", [], isRepeat: true)), "押し続けたキーリピートは捨てる")
    XCTAssertTrue(pane.handleCycleKey(tab))
    XCTAssertEqual(pane.group?.editor.screen, .changes, "Files の次は端を回って Changes")
    XCTAssertTrue(pane.handleCycleKey(tab))
    XCTAssertEqual(pane.group?.editor.screen, .pullRequest)

    pane.isCyclingScreens = false
    pumpMain(until: { hosted.window.firstResponder === hosted.list }, "前提: 一覧にフォーカスが戻る")
    XCTAssertTrue(pane.handleCycleKey(shiftTab))
    XCTAssertEqual(pane.group?.editor.screen, .changes, "⇧Tab は逆順")
    XCTAssertTrue(
      pane.keyRepeatIsSwallowed(.key("\u{19}", .shift, isRepeat: true)), "⇧Tab のキーリピートも捨てる")
    XCTAssertTrue(pane.handleCycleKey(shiftTab))
    XCTAssertEqual(pane.group?.editor.screen, .files, "Changes の前は端を回って Files")
  }

  /// 字を打つ場（編集できる本文・入力欄）では、Tab はフォーカスの受け手への入力になり、⌃Tab で画面が切り替わる。フォーカスが面の外にあれば、
  /// どのキーも素通しする。
  func testTypingPlacesKeepTabAndControlTabStillCycles() throws {
    let root = try registeredRoot()
    let hosted = host(root)
    let pane = hosted.pane
    let url = URL(fileURLWithPath: root).appendingPathComponent("c.swift")
    try Data("let c = 1\n".utf8).write(to: url)
    pane.open(url, as: .pinned)
    let document = try XCTUnwrap(pane.document)
    XCTAssertTrue(hosted.window.firstResponder === document.surface.responder, "前提: 本文にフォーカス")

    XCTAssertFalse(pane.handleCycleKey(tab), "本文の Tab は字下げ")
    XCTAssertFalse(pane.handleCycleKey(shiftTab), "本文の ⇧Tab は字下げ戻し")
    XCTAssertEqual(pane.group?.editor.screen, .files)
    XCTAssertTrue(pane.handleCycleKey(controlTab), "⌃Tab は本文からでも切り替える")
    XCTAssertEqual(pane.group?.editor.screen, .changes)

    pane.switchScreen(.files)
    pane.isCyclingScreens = false
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 80, height: 20))
    pane.addSubview(field)
    XCTAssertTrue(hosted.window.makeFirstResponder(field))
    XCTAssertFalse(pane.handleCycleKey(tab), "入力欄の Tab は欄へ")
    XCTAssertTrue(pane.handleCycleKey(.key("\u{19}", [.control, .shift])), "⌃⇧Tab は入力欄からでも切り替える")
    XCTAssertEqual(pane.group?.editor.screen, .pullRequest, "⌃⇧Tab は逆順")

    field.removeFromSuperview()
    let outsider = NSTextField(frame: NSRect(x: 0, y: 0, width: 80, height: 20))
    hosted.window.contentView?.superview?.addSubview(outsider)
    XCTAssertTrue(hosted.window.makeFirstResponder(outsider))
    XCTAssertFalse(pane.handleCycleKey(controlTab), "面の外のフォーカスには効かない")
    XCTAssertFalse(pane.handleCycleKey(.key("\t", .command)), "⌘ つきは循環のキーでない")
  }

  /// 循環の途中は、Tab で着いた Files の本文でも、続く Tab で画面を切り替え、本文を書き換えない。循環の途中を解けば、本文の Tab は
  /// 字下げに戻る。
  func testCyclingContinuesThroughTheBodyItArrivesAt() throws {
    let root = try registeredRoot()
    let hosted = host(root)
    let pane = hosted.pane
    let url = URL(fileURLWithPath: root).appendingPathComponent("c.swift")
    try Data("let c = 1\n".utf8).write(to: url)
    pane.open(url, as: .pinned)
    let document = try XCTUnwrap(pane.document)
    shownWithRows(hosted)
    pumpMain(until: { hosted.window.firstResponder === hosted.list }, "前提: 一覧にフォーカス")

    XCTAssertTrue(pane.handleCycleKey(tab))
    XCTAssertEqual(pane.group?.editor.screen, .files)
    XCTAssertTrue(hosted.window.firstResponder === document.surface.responder, "前提: 着いた本文にフォーカス")
    XCTAssertTrue(pane.handleCycleKey(tab), "循環の途中は本文でも切り替える")
    XCTAssertEqual(pane.group?.editor.screen, .changes)
    XCTAssertFalse(document.isDirty, "本文は書き換わらない")

    pane.switchScreen(.files)
    pane.isCyclingScreens = false
    XCTAssertFalse(pane.handleCycleKey(tab), "循環の途中を解けば、本文の Tab は字下げ")
  }

  /// フォーカスの受け手が変換中（未確定の字がある）なら、⌃Tab も、循環の途中の Tab も素通しする（キーは日本語入力へ）。
  func testCompositionKeepsEveryCycleKey() throws {
    let root = try registeredRoot()
    let hosted = host(root)
    let pane = hosted.pane
    let url = URL(fileURLWithPath: root).appendingPathComponent("c.swift")
    try Data("let c = 1\n".utf8).write(to: url)
    pane.open(url, as: .pinned)
    let client = try XCTUnwrap(pane.document?.surface.responder as? NSTextInputClient)
    client.setMarkedText(
      "か", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertTrue(client.hasMarkedText(), "前提: 変換中")

    XCTAssertFalse(pane.handleCycleKey(controlTab), "変換中の ⌃Tab は日本語入力へ")
    pane.isCyclingScreens = true
    XCTAssertFalse(pane.handleCycleKey(tab), "循環の途中でも、変換中の Tab は日本語入力へ")
    XCTAssertEqual(pane.group?.editor.screen, .files)
    client.unmarkText()
  }
}
