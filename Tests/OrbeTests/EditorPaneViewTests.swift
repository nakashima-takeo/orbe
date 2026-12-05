import AppKit
import XCTest

@testable import Orbe

/// 面の中身——焦点の文書があればそのテキスト面が全面に載り、焦点の行き先とクリックの受け方が変わる。
///
/// 壊れると何が起きるか。文書があるのに pane が焦点の行き先だと打鍵がテキスト面に届かない。hitTest が
/// self 固定のままだとテキスト面をクリックできない。
@MainActor
final class EditorPaneViewTests: OrbeTestCase {
  func testShowingADocumentMountsItsSurfaceAndMovesTheFocusTarget() throws {
    let tab = TerminalTab.alone(cwd: "/tmp", editorSurfaces: EditorSurfaces(queriesRoot: nil))
    let pane = tab.group.view.editor
    let window = hostEditor(tab, width: 600)
    window.makeFirstResponder(pane)
    XCTAssertTrue(pane.focusTarget === pane, "空状態の行き先は pane")

    let url = try caseFile("a.swift", "let a = 1\n")
    let document = try XCTUnwrap(try tab.group.editor.open(url, as: .pinned))
    XCTAssertTrue(pane.document === document, "セッションの変化が器へ写る")
    XCTAssertTrue(document.surface.placeView.superview === pane.belowBar)
    XCTAssertEqual(document.surface.placeView.frame, pane.bodyRect, "骨の右下の本体いっぱい")
    XCTAssertTrue(pane.focusTarget === document.surface.placeView, "行き先はテキスト面")
    XCTAssertTrue(window.firstResponder === document.surface.placeView, "配下にあった焦点は行き先へ移る")

    let point = pane.convert(
      NSPoint(x: pane.bodyRect.midX, y: pane.bodyRect.midY), to: pane.superview)
    XCTAssertFalse(pane.hitTest(point) === pane, "文書を見せている間は中身がクリックを受ける")

    tab.group.editor.close(document)
    XCTAssertNil(pane.document)
    XCTAssertNil(document.surface.placeView.superview)
    XCTAssertTrue(pane.focusTarget === pane)
    XCTAssertTrue(pane.hitTest(point) === pane, "空状態では面自身が受ける")
  }

  /// 文書を切り替えると見せる面が入れ替わり、それぞれの文書の本文・undo はその文書の面に残る
  /// （面を 1 つ使い回して本文を差し替えていれば、戻ったときに undo も本文も失われる）。
  func testSwitchingDocumentsSwapsTheSurfacesAndKeepsEachDocumentsState() throws {
    let tab = TerminalTab.alone(cwd: "/tmp", editorSurfaces: EditorSurfaces(queriesRoot: nil))
    let pane = tab.group.view.editor
    let window = hostEditor(tab, width: 600)
    let first = try tab.group.editor.open(try caseFile("one.txt", "one"), as: .pinned)
    let second = try tab.group.editor.open(try caseFile("two.txt", "two"), as: .pinned)
    window.makeFirstResponder(second.surface.placeView)

    first.surface.placeView.keyDown(with: .key("X", []))
    XCTAssertEqual(bodyText(first), "Xone")
    XCTAssertTrue(pane.document === second, "見せているのは焦点の文書の面")
    XCTAssertNil(first.surface.placeView.superview, "焦点でない文書の面は外れている")

    tab.group.editor.activate(first)
    XCTAssertTrue(pane.document === first)
    XCTAssertTrue(first.surface.placeView.superview === pane.belowBar)
    XCTAssertNil(second.surface.placeView.superview)
    XCTAssertEqual(bodyText(first), "Xone", "戻っても本文はその文書の面に残っている")

    first.surface.placeView.undoManager?.undo()
    XCTAssertEqual(bodyText(first), "one", "undo 履歴も文書ごとに残っている")
  }

  /// 見せる文書が入れ替わるとき、面の中にあった焦点は新しい行き先（次の文書の面・空状態なら面自身）へ移る。
  /// 前の面を外すと AppKit が first responder を窓へ戻すので、「中にあった」は外す前に取っていなければ
  /// ならない——外した後に見ると焦点は窓に落ちたままになり、切り替えても閉じても打鍵の行き先が消える。
  func testSwappingTheShownDocumentKeepsTheFocusInsideThePane() throws {
    let tab = TerminalTab.alone(cwd: "/tmp", editorSurfaces: EditorSurfaces(queriesRoot: nil))
    let window = hostEditor(tab, width: 600)
    let first = try tab.group.editor.open(try caseFile("p.txt", "p"), as: .pinned)
    let second = try tab.group.editor.open(try caseFile("q.txt", "q"), as: .pinned)
    window.makeFirstResponder(second.surface.placeView)

    tab.group.editor.activate(first)
    XCTAssertTrue(window.firstResponder === first.surface.placeView, "切り替えた先の面へ移る")

    tab.group.editor.close(first)
    XCTAssertTrue(window.firstResponder === second.surface.placeView, "閉じたら残る文書の面へ移る")

    tab.group.editor.close(second)
    XCTAssertTrue(window.firstResponder === tab.group.view.editor, "最後の文書を閉じたら面自身へ")
  }

  /// 面の外（端末）に焦点があるときに文書を開いても、焦点は奪わない。
  func testOpeningADocumentDoesNotStealFocusFromOutsideThePane() throws {
    let tab = TerminalTab.alone(cwd: "/tmp", editorSurfaces: EditorSurfaces(queriesRoot: nil))
    let window = hostEditor(tab, width: 600)
    let outsider = NSTextField(frame: .zero)
    tab.group.view.addSubview(outsider)
    window.makeFirstResponder(outsider)

    let document = try tab.group.editor.open(try caseFile("d.txt", "x"), as: .pinned)

    XCTAssertTrue(tab.group.view.editor.document === document, "面の中身は入れ替わる")
    XCTAssertFalse(
      window.firstResponder === document.surface.placeView, "面の外にある焦点は動かさない")
  }

  /// 面のクリックは焦点の行き先（文書があればテキスト面）へ焦点を運ぶ。pane 自身を指すと、テキスト面が
  /// 覆っていない余白を押しただけで打鍵が消える。
  func testMouseDownFocusesTheFocusTarget() throws {
    let tab = TerminalTab.alone(cwd: "/tmp", editorSurfaces: EditorSurfaces(queriesRoot: nil))
    let pane = tab.group.view.editor
    let window = hostEditor(tab, width: 600)
    window.makeFirstResponder(nil)

    pane.mouseDown(with: .mouse(.leftMouseDown, at: pane.centerInWindow, in: window))
    XCTAssertTrue(window.firstResponder === pane, "空状態では面自身")

    let document = try tab.group.editor.open(try caseFile("m.txt", "x"), as: .pinned)
    window.makeFirstResponder(nil)
    pane.mouseDown(with: .mouse(.leftMouseDown, at: pane.centerInWindow, in: window))
    XCTAssertTrue(window.firstResponder === document.surface.placeView, "文書があればテキスト面")
  }
}
