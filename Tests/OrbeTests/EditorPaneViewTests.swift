import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

@MainActor
final class EditorPaneViewTests: OrbeTestCase {
  func testShowingADocumentMountsItsSurfaceAndMovesTheFocusTarget() throws {
    let tab = LoneTab(cwd: "/tmp", editorSurfaces: EditorSurfaces(queriesRoot: nil))
    let pane = tab.faces.view.editor
    let window = hostEditor(tab, width: 600)
    window.makeFirstResponder(pane)
    XCTAssertTrue(pane.focusTarget === pane, "空状態の行き先は pane")

    let url = try caseFile("a.swift", "let a = 1\n")
    let document = try XCTUnwrap(try tab.faces.editor.open(url, as: .pinned))
    XCTAssertTrue(pane.document === document, "セッションの変化が器へ写る")
    let view = document.surface.placeView
    XCTAssertTrue(view.superview === pane.belowBar)
    XCTAssertEqual(view.frame, pane.bodyRect, "骨の右下の本体いっぱい")
    XCTAssertTrue(pane.focusTarget === view, "行き先は文書の並び")
    XCTAssertTrue(window.firstResponder === view, "配下にあった焦点は行き先へ移る")

    let point = pane.convert(
      NSPoint(x: pane.bodyRect.midX, y: pane.bodyRect.midY), to: pane.superview)
    XCTAssertFalse(pane.hitTest(point) === pane, "文書を見せている間は中身がクリックを受ける")

    tab.faces.editor.close(document)
    XCTAssertNil(pane.document)
    XCTAssertNil(view.superview)
    XCTAssertTrue(pane.focusTarget === pane)
    window.makeFirstResponder(nil)
    placeOffscreen(window)
    try click(pane, at: NSPoint(x: pane.bodyRect.midX, y: pane.bodyRect.midY))
    pumpMain(until: { window.firstResponder === pane }, "空状態の案内を押しても焦点が移らない")
  }

  func testSwitchingDocumentsSwapsTheSurfacesAndKeepsEachDocumentsState() throws {
    let tab = LoneTab(cwd: "/tmp", editorSurfaces: EditorSurfaces(queriesRoot: nil))
    let pane = tab.faces.view.editor
    let window = hostEditor(tab, width: 600)
    let first = try tab.faces.editor.open(try caseFile("one.txt", "one"), as: .pinned)
    let second = try tab.faces.editor.open(try caseFile("two.txt", "two"), as: .pinned)
    window.makeFirstResponder(second.surface.placeView)

    first.surface.placeView.keyDown(with: .key("X", []))
    XCTAssertEqual(bodyText(first), "Xone")
    XCTAssertTrue(pane.document === second, "見せているのは焦点の文書の面")
    XCTAssertNil(first.surface.placeView.superview, "焦点でない文書の面は外れている")

    tab.faces.editor.activate(first)
    XCTAssertTrue(pane.document === first)
    XCTAssertTrue(first.surface.placeView.superview === pane.belowBar)
    XCTAssertNil(second.surface.placeView.superview)
    XCTAssertEqual(bodyText(first), "Xone", "戻っても本文はその文書の面に残っている")

    first.surface.placeView.undoManager?.undo()
    XCTAssertEqual(bodyText(first), "one", "undo 履歴も文書ごとに残っている")
  }

  func testSwitchingDocumentsKeepsEachDocumentsScrollPosition() throws {
    let tab = LoneTab(
      cwd: "/tmp", editorSurfaces: EditorSurfaces(queriesRoot: nil, style: EditorStyle.unwrapped))
    let pane = tab.faces.view.editor
    hostEditor(tab, width: 600)
    let long = (0..<100).map { "line \($0) " + String(repeating: "x", count: 300) }
    let first = try tab.faces.editor.open(
      try caseFile("one.txt", long.joined(separator: "\n")), as: .pinned)
    let second = try tab.faces.editor.open(try caseFile("two.txt", "two"), as: .pinned)
    tab.faces.editor.activate(first)
    pane.layoutSubtreeIfNeeded()
    let surface = try XCTUnwrap(first.surface as? MetalTextSurface)
    pumpMain(
      until: {
        _ = surface.snapshot()
        return surface.scrollState().limits.maximum.x > 400
      }, "長い行を測る")
    surface.scroll(toFirstLine: 40)
    surface.scroll(toX: 400)
    surface.flush()
    XCTAssertEqual(surface.viewport.top.line, 40, "前提: 先頭の行が 40")
    XCTAssertEqual(surface.scrollPosition.x, 400, "前提: 横へ送った")

    tab.faces.editor.activate(second)
    pane.layoutSubtreeIfNeeded()
    XCTAssertTrue(pane.document === second, "前提: 別の文書へ切り替えた")
    tab.faces.editor.activate(first)
    pane.layoutSubtreeIfNeeded()
    surface.flush()
    XCTAssertEqual(surface.viewport.top.line, 40, "縦の位置が残っている")
    XCTAssertEqual(surface.scrollPosition.x, 400, "横の位置が残っている")
  }

  func testSwappingTheShownDocumentKeepsTheFocusInsideThePane() throws {
    let tab = LoneTab(cwd: "/tmp", editorSurfaces: EditorSurfaces(queriesRoot: nil))
    let window = hostEditor(tab, width: 600)
    let first = try tab.faces.editor.open(try caseFile("p.txt", "p"), as: .pinned)
    let second = try tab.faces.editor.open(try caseFile("q.txt", "q"), as: .pinned)
    window.makeFirstResponder(second.surface.placeView)

    tab.faces.editor.activate(first)
    XCTAssertTrue(window.firstResponder === first.surface.placeView, "切り替えた先の面へ移る")

    tab.faces.editor.close(first)
    XCTAssertTrue(window.firstResponder === second.surface.placeView, "閉じたら残る文書の面へ移る")

    tab.faces.editor.close(second)
    XCTAssertTrue(window.firstResponder === tab.faces.view.editor, "最後の文書を閉じたら面自身へ")
  }

  func testMouseDownFocusesTheFocusTarget() throws {
    let tab = LoneTab(cwd: "/tmp", editorSurfaces: EditorSurfaces(queriesRoot: nil))
    let pane = tab.faces.view.editor
    let window = hostEditor(tab, width: 600)
    window.makeFirstResponder(nil)

    pane.mouseDown(with: .mouse(.leftMouseDown, at: pane.centerInWindow, in: window))
    XCTAssertTrue(window.firstResponder === pane, "空状態では面自身")

    let document = try tab.faces.editor.open(try caseFile("m.txt", "x"), as: .pinned)
    window.makeFirstResponder(nil)
    pane.mouseDown(with: .mouse(.leftMouseDown, at: pane.centerInWindow, in: window))
    XCTAssertTrue(window.firstResponder === document.surface.placeView, "文書があればテキスト面")
  }
}
