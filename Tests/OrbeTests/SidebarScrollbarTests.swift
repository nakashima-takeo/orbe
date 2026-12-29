import AppKit
import OrbeEditorCore
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class SidebarScrollbarTests: OrbeTestCase {
  func testGeometryClampsThePositionDuringTheRubberBand() {
    let above = SidebarScrollbar.Metrics(position: -30, total: 1000, visible: 200).geometry
    XCTAssertEqual(above.sliderPosition, 0, "上へ弾んでもつまみは上端")
    let below = SidebarScrollbar.Metrics(position: 900, total: 1000, visible: 200).geometry
    XCTAssertEqual(
      below.sliderPosition + below.sliderLength, 200, "下へ弾んでもつまみは下端")
  }

  @MainActor
  private struct Tree {
    let tab: WorkspaceTab
    let pane: EditorPaneView
    let window: NSWindow
    let scroll: NSScrollView
    let document: NSView

    func move(to y: CGFloat) {
      scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
      scroll.reflectScrolledClipView(scroll.contentView)
    }

    func geometry(at y: CGFloat) -> ScrollbarGeometry {
      SidebarScrollbar.Metrics(
        position: y, total: document.frame.height, visible: scroll.documentVisibleRect.height
      ).geometry
    }

    func mouse(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
      NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
  }

  private func hostTree(opening: String? = nil) throws -> Tree {
    let dir = TestScratch.caseDir.appendingPathComponent("tree")
    for index in 0..<40 {
      try FileManager.default.createDirectory(
        at: dir.appendingPathComponent(String(format: "d%02d", index)),
        withIntermediateDirectories: true)
    }
    let tab = WorkspaceTab.alone(cwd: dir.path, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    if let opening {
      let file = dir.appendingPathComponent(opening)
      try "x\n".write(to: file, atomically: true, encoding: .utf8)
      _ = try tab.group.editor.open(file, as: .pinned)
    }
    let window = hostEditor(tab, width: 900, height: 240)
    placeOffscreen(window)
    let scroll = try XCTUnwrap(scrollView(in: tab.group.view.editor.sideHost))
    let document = try XCTUnwrap(scroll.documentView)
    pumpMain(until: { document.frame.height > scroll.documentVisibleRect.height * 2 }, "ツリーが溢れる")
    return Tree(
      tab: tab, pane: tab.group.view.editor, window: window, scroll: scroll, document: document)
  }

  private func thumbCenter(_ tree: Tree) throws -> NSPoint {
    let frame = try XCTUnwrap(treeThumbFrame(tree.pane))
    return NSPoint(x: frame.midX, y: frame.midY)
  }

  private func thumbFrame(_ tree: Tree, at position: CGFloat) -> NSRect {
    let geometry = tree.geometry(at: position)
    let width = Theme.Layout.editorSidebarScrollbar
    return tree.scroll.convert(
      NSRect(
        x: tree.scroll.bounds.maxX - width, y: geometry.sliderPosition, width: width,
        height: geometry.sliderLength), to: nil)
  }

  private func thumbIsDrawn(_ tree: Tree) -> Bool {
    (try? thumbIsDrawn(tree, in: PaneProbe(tree.pane))) == true
  }

  private func thumbIsDrawn(_ tree: Tree, in probe: PaneProbe) throws -> Bool {
    let frame = try XCTUnwrap(treeThumbFrame(tree.pane))
    let track = tree.scroll.convert(tree.scroll.bounds, to: nil)
    func differs(_ y: CGFloat) throws -> Bool {
      guard y > track.minY, y < track.maxY else { return false }
      let on = tree.pane.convert(NSPoint(x: frame.midX, y: y), from: nil)
      let beside = tree.pane.convert(NSPoint(x: frame.minX - 6, y: y), from: nil)
      return try !PaneProbe.same(probe.rgb(on.x, y: on.y), probe.rgb(beside.x, y: beside.y))
    }
    return try differs(frame.minY + 2) && differs(frame.maxY - 2)
      && !differs(frame.minY - 3) && !differs(frame.maxY + 3)
  }

  private func hover(_ tree: Tree, _ point: NSPoint) {
    movePointer(tree.pane, to: tree.pane.convert(point, from: nil), over: tree.pane.sideHost)
    pumpMain(until: { thumbIsDrawn(tree) }, "ポインタを乗せると、つまみが現れる")
  }

  private func move(_ tree: Tree, to position: CGFloat) {
    tree.move(to: position)
    pumpMain(until: { thumbIsDrawn(tree) }, "つまみが、送った位置に描かれる")
  }

  func testTheTreeThumbAppearsOnlyAfterScrollingWithThePointerOutside() throws {
    let tree = try hostTree()
    let pane = tree.pane
    let rowHeight = Theme.Layout.editorRow
    let initialHeight = CGFloat(pane.tree.rows.count + 1) * rowHeight
    let marker = "d05"
    pane.tree.menuTarget = marker

    func thumbAfterLayout(height: CGFloat, position: CGFloat) throws -> Bool {
      pumpMain(
        until: {
          let visible = tree.scroll.documentVisibleRect
          let rows = pane.explorerLayout.rows
          return !visible.isEmpty && visible.minY == position
            && tree.document.frame.height == height
            && abs(rows.viewport.height - visible.height) < 1
            && abs(rows.viewport.minY - rows.contentTop - position) < 1
        }, "ツリーの内容の高さ \(height) と縦位置 \(position) の反映")
      flush(tree.window)
      pane.sideHost._renderForTest(interval: 0)
      pane.sideHost._renderForTest(interval: Theme.Motion.editorSliderFadeIn)

      let track = tree.scroll.convert(tree.scroll.bounds, to: pane)
      let pointer = pane.convert(tree.window.mouseLocationOutsideOfEventStream, from: nil)
      XCTAssertFalse(track.contains(pointer), "ポインタはツリーの外")
      XCTAssertTrue(tree.geometry(at: position).isNeeded, "内容が表示領域を超過")
      let index = try XCTUnwrap(pane.tree.rows.firstIndex { $0.id == marker })
      let y = track.minY + (CGFloat(index) + 0.5) * rowHeight - position
      let inset = Theme.Layout.editorTreeInset
      let edge = track.minX + inset + Theme.Layout.editorMenuTargetStroke / 2
      let image = try probe(pane) { image in
        try !PaneProbe.same(image.rgb(edge, y: y), image.rgb(track.minX + inset / 2, y: y))
      }
      return try thumbIsDrawn(tree, in: image)
    }

    XCTAssertFalse(try thumbAfterLayout(height: initialHeight, position: 0), "初回表示")
    _ = try caseFile("tree/d00/child.txt", "x")
    pane.tree.expand("d00")
    let expandedHeight = initialHeight + rowHeight
    XCTAssertFalse(try thumbAfterLayout(height: expandedHeight, position: 0), "内容の高さだけが変化")
    let position = 3 * rowHeight
    tree.move(to: position)
    XCTAssertTrue(try thumbAfterLayout(height: expandedHeight, position: position), "縦位置の変化で表示")
  }

  func testTheWheelOverTheTreeThumbScrollsTheTree() throws {
    let tree = try hostTree()
    let thumb = thumbFrame(tree, at: 100)
    hover(tree, NSPoint(x: thumb.midX, y: thumb.midY))
    move(tree, to: 100)
    let wheel = try XCTUnwrap(
      CGEvent(
        scrollWheelEvent2Source: SyntheticInput.source, units: .line, wheelCount: 1, wheel1: -3,
        wheel2: 0,
        wheel3: 0))
    let point = try thumbCenter(tree)
    let flip = NSScreen.screens.first?.frame.height ?? 0
    wheel.location = CGPoint(x: point.x, y: flip - point.y)
    tree.window.sendEvent(try XCTUnwrap(NSEvent(cgEvent: wheel)))
    pumpMain(until: { tree.scroll.documentVisibleRect.minY > 100 }, "ツリーが送られる")
  }

  func testDraggingTheTreeThumbScrollsByTheDistance() throws {
    let tree = try hostTree()
    let start = try thumbCenter(tree)
    hover(tree, start)
    NSApp.sendEvent(tree.mouse(.leftMouseDown, start))
    for step in 1...10 {
      NSApp.sendEvent(
        tree.mouse(.leftMouseDragged, NSPoint(x: start.x, y: start.y - CGFloat(step) * 5)))
    }
    let expected = tree.geometry(at: 0).position(afterDragging: 50)
    waitUntil(10) { abs(tree.scroll.documentVisibleRect.minY - expected) <= 1 }
    pumpMain(until: { thumbIsDrawn(tree) }, "つまみが、送られた位置に描かれる")
    XCTAssertEqual(
      tree.scroll.documentVisibleRect.minY, expected, accuracy: 1, "引いた 50pt ぶん送られる")
    let end = NSPoint(x: start.x, y: start.y - 1000)
    NSApp.sendEvent(tree.mouse(.leftMouseDragged, end))
    waitUntil(10) { abs(tree.scroll.documentVisibleRect.maxY - tree.document.frame.height) <= 1 }
    XCTAssertEqual(
      tree.scroll.documentVisibleRect.maxY, tree.document.frame.height, accuracy: 1, "末尾まで届く")
    XCTAssertEqual(
      tree.document.frame.height, CGFloat(tree.pane.tree.rows.count + 1) * Theme.Layout.editorRow,
      accuracy: 1, "末尾は最後の行の下の 1 行分の空き")
    NSApp.sendEvent(tree.mouse(.leftMouseUp, end))
  }

  func testTheTreeKeepsItsScrollPositionAcrossPanelChangesAndClosing() throws {
    let tree = try hostTree()
    tree.move(to: 100)
    let pane = tree.pane
    var active = tree.scroll
    for (name, away, back) in [
      ("中身を替える", { pane.filesPanel = .search }, { pane.filesPanel = .files }),
      ("画面を替える", { pane.switchScreen(.changes) }, { pane.switchScreen(.files) }),
      ("左の列を閉じる", { pane.toggleSidebar() }, { pane.toggleSidebar() }),
    ] {
      away()
      pumpMain(until: { self.scrollView(in: pane.sideHost) !== active }, "\(name): ツリーが外れる")
      back()
      pumpMain(
        until: {
          guard let scroll = self.scrollView(in: pane.sideHost), scroll !== active else {
            return false
          }
          return abs(scroll.documentVisibleRect.minY - 100) < 1
        }, "\(name): 作り直したツリーが前の位置に戻る")
      active = try XCTUnwrap(scrollView(in: pane.sideHost))
    }
    active.contentView.scroll(to: .zero)
    active.reflectScrolledClipView(active.contentView)
    pane.filesPanel = .search
    pumpMain(until: { self.scrollView(in: pane.sideHost) !== active }, "先頭へ戻した直後にツリーが外れる")
    pane.filesPanel = .files
    pumpMain(
      until: {
        guard let scroll = self.scrollView(in: pane.sideHost),
          scroll !== active, scroll !== pane.searchResults,
          let document = scroll.documentView
        else { return false }
        return document.frame.height > scroll.documentVisibleRect.height * 2
      }, "先頭へ戻した直後に隠してもツリーが溢れるまで作り直される")
    let rebuilt = try XCTUnwrap(scrollView(in: pane.sideHost))
    flush(tree.window)
    nextTurn()
    XCTAssertEqual(
      rebuilt.documentVisibleRect.minY, 0, "先頭へ戻した直後に隠しても古い位置へ引き戻されない")
  }

  func testTheFirstTreeShowsTheRowOfTheCurrentDocument() throws {
    let tree = try hostTree(opening: "d38/f.txt")
    XCTAssertEqual(tree.pane.tree.selected, "d38/f.txt", "前提: 今の文書の行が選ばれている")
    pumpMain(
      until: {
        guard let row = tree.pane.tree.rows.firstIndex(where: { $0.id == "d38/f.txt" }) else {
          return false
        }
        let top = CGFloat(row) * Theme.Layout.editorRow
        let visible = tree.scroll.documentVisibleRect
        return top >= visible.minY && top + Theme.Layout.editorRow <= visible.maxY
      }, "初めて出したツリーが、今の文書の行を見せる")

    let bare = try hostTree()
    XCTAssertNil(bare.pane.tree.selected, "前提: 今の文書が無い")
    nextTurn()
    XCTAssertEqual(bare.scroll.documentVisibleRect.minY, 0, "今の文書が無ければ先頭から出す")
  }

  func testTheRebuiltTreeShowsTheRowOfADocumentOpenedWhileItWasHidden() throws {
    let tree = try hostTree()
    let pane = tree.pane
    let file = TestScratch.caseDir.appendingPathComponent("tree/d38/f.txt")
    try "x\n".write(to: file, atomically: true, encoding: .utf8)
    func rebuiltScroll() -> NSScrollView? {
      guard let scroll = scrollView(in: pane.sideHost), scroll !== tree.scroll else { return nil }
      return scroll
    }

    pane.filesPanel = .search
    pumpMain(until: { self.scrollView(in: pane.sideHost) !== tree.scroll }, "ツリーが外れる")
    _ = try tree.tab.group.editor.open(file, as: .pinned)
    XCTAssertEqual(pane.tree.selected, "d38/f.txt", "前提: 隠れている間に選択が替わる")
    pane.showExplorer()
    pumpMain(
      until: {
        guard let scroll = rebuiltScroll(),
          let row = pane.tree.rows.firstIndex(where: { $0.id == "d38/f.txt" })
        else { return false }
        let top = CGFloat(row) * Theme.Layout.editorRow
        let visible = scroll.documentVisibleRect
        return top >= visible.minY && top + Theme.Layout.editorRow <= visible.maxY
      }, "作り直したツリーが、選択の行を見せる")
    let revealed = try XCTUnwrap(rebuiltScroll())
    let position: CGFloat = 20
    revealed.contentView.scroll(to: NSPoint(x: 0, y: position))
    revealed.reflectScrolledClipView(revealed.contentView)

    pane.filesPanel = .search
    pumpMain(until: { self.scrollView(in: pane.sideHost) !== revealed }, "ツリーが外れる")
    pane.showExplorer()
    pumpMain(
      until: {
        guard let scroll = self.scrollView(in: pane.sideHost), scroll !== revealed else {
          return false
        }
        return abs(scroll.documentVisibleRect.minY - position) < 1
      }, "選択が替わらなければ、前の位置に戻る")
  }

  func testPressingTheTreeThumbDoesNotSelectTheRowUnderIt() throws {
    let tree = try hostTree()
    let thumb = thumbFrame(tree, at: 100)
    let point = NSPoint(x: thumb.midX, y: thumb.midY)
    hover(tree, point)
    move(tree, to: 100)
    deliverClick(at: point, in: tree.window)
    XCTAssertNil(tree.pane.tree.selected, "つまみ")
  }

  func testPressingTheBandOutsideTheTreeThumbSelectsTheRow() throws {
    let tree = try hostTree()
    let position: CGFloat = 100
    let thumb = thumbFrame(tree, at: position)
    let band = NSPoint(x: thumb.minX + 2, y: thumb.minY - Theme.Layout.editorRow)
    hover(tree, band)
    move(tree, to: position)
    deliverClick(at: band, in: tree.window)
    let bandY = tree.scroll.convert(band, from: nil).y
    let row = tree.pane.tree.rows[Int((position + bandY) / Theme.Layout.editorRow)]
    XCTAssertEqual(
      tree.pane.tree.selected, row.id,
      "帯のつまみの外を押せば、離すイベントの配送の中で行が選ばれる。これが待たずに成り立たなくなれば、"
        + "testPressingTheTreeThumbDoesNotSelectTheRowUnderIt の確かめる時点も成り立たない")
  }
}
