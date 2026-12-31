import AppKit
import OrbeEditorCore
import OrbeTestSupport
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
  struct Tree {
    let tab: LoneTab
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

    func rowID(at point: NSPoint) throws -> String {
      let local = scroll.convert(point, from: nil)
      XCTAssertTrue(scroll.bounds.insetBy(dx: Theme.Layout.editorTreeInset, dy: 0).contains(local))
      let index = Int((scroll.documentVisibleRect.minY + local.y) / Theme.Layout.editorRow)
      let rows = pane.tree.rows
      return try XCTUnwrap(rows.indices.contains(index) ? rows[index].id : nil)
    }

    func send(_ type: NSEvent.EventType, at point: NSPoint) {
      let event = NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
      NSApp.sendEvent(event)
    }
  }

  func hostTree(opening: String? = nil) throws -> Tree {
    let dir = TestScratch.caseDir.appendingPathComponent("tree")
    for index in 0..<40 {
      try FileManager.default.createDirectory(
        at: dir.appendingPathComponent(String(format: "d%02d", index)),
        withIntermediateDirectories: true)
    }
    let tab = LoneTab(cwd: dir.path, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    if let opening {
      let file = dir.appendingPathComponent(opening)
      try "x\n".write(to: file, atomically: true, encoding: .utf8)
      _ = try tab.faces.editor.open(file, as: .pinned)
    }
    let window = hostEditor(tab, width: 900, height: 240)
    placeOffscreen(window)
    let scroll = try XCTUnwrap(scrollView(in: tab.faces.view.editor.sideHost))
    let document = try XCTUnwrap(scroll.documentView)
    pumpMain(until: { document.frame.height > scroll.documentVisibleRect.height * 2 }, "ツリーが溢れる")
    return Tree(
      tab: tab, pane: tab.faces.view.editor, window: window, scroll: scroll, document: document)
  }

  func pointOnThumb(_ thumb: NSRect) -> NSPoint {
    NSPoint(x: thumb.minX + 2, y: thumb.midY)
  }

  func hitsThumb(_ scroll: NSScrollView) throws -> Bool {
    let thumb = try XCTUnwrap(scroll.subviews.compactMap { $0 as? SidebarScrollbar }.first)
    XCTAssertFalse(thumb.frame.isEmpty)
    return thumb.hitTest(NSPoint(x: thumb.frame.midX, y: thumb.frame.midY)) === thumb
  }

  func thumbFrame(_ tree: Tree, at position: CGFloat) -> NSRect {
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
    let x = track.maxX - Theme.Layout.editorTreeInset / 2
    func color(_ y: CGFloat) throws -> [Int] {
      let point = tree.pane.convert(NSPoint(x: x, y: y), from: nil)
      return try probe.rgb(point.x, y: point.y)
    }
    let center = try color(frame.midY)
    func matchesCenter(_ y: CGFloat) throws -> Bool {
      guard y > track.minY, y < track.maxY else { return false }
      return try PaneProbe.same(center, color(y))
    }
    return try matchesCenter(frame.minY + 2) && matchesCenter(frame.maxY - 2)
      && !matchesCenter(frame.minY - 3) && !matchesCenter(frame.maxY + 3)
  }

  func hover(_ tree: Tree, _ point: NSPoint) {
    movePointer(tree.pane, to: tree.pane.convert(point, from: nil), over: tree.pane.sideHost)
    pumpMain(until: { thumbIsDrawn(tree) }, "ポインタを乗せると、つまみが現れる")
  }

  func move(_ tree: Tree, to position: CGFloat) {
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

  private func wheel(_ delta: Int32, at point: NSPoint, in window: NSWindow) throws {
    let wheel = try XCTUnwrap(
      CGEvent(
        scrollWheelEvent2Source: SyntheticInput.source, units: .line, wheelCount: 1,
        wheel1: delta, wheel2: 0, wheel3: 0))
    let flip = NSScreen.screens.first?.frame.height ?? 0
    wheel.location = CGPoint(x: point.x, y: flip - point.y)
    window.sendEvent(try XCTUnwrap(NSEvent(cgEvent: wheel)))
  }

  func testTheWheelOverTheTreeThumbScrollsTheTree() throws {
    let tree = try hostTree()
    let point = pointOnThumb(thumbFrame(tree, at: 100))
    hover(tree, point)
    move(tree, to: 100)
    try wheel(-3, at: point, in: tree.window)
    pumpMain(until: { tree.scroll.documentVisibleRect.minY > 100 }, "ホイールによるツリーの移動")
  }

  func testDraggingTheTreeThumbScrollsByTheDistance() throws {
    let tree = try hostTree()
    let start = pointOnThumb(thumbFrame(tree, at: 0))
    hover(tree, start)
    tree.send(.leftMouseDown, at: start)
    for step in 1...10 {
      tree.send(.leftMouseDragged, at: NSPoint(x: start.x, y: start.y - CGFloat(step) * 5))
    }
    let expected = tree.geometry(at: 0).position(afterDragging: 50)
    pumpMain(until: { thumbIsDrawn(tree) }, "つまみが、送られた位置に描かれる")
    XCTAssertEqual(
      tree.scroll.documentVisibleRect.minY, expected, accuracy: 1, "引いた 50pt ぶん送られる")
    let end = NSPoint(x: start.x, y: start.y - 1000)
    tree.send(.leftMouseDragged, at: end)
    XCTAssertEqual(
      tree.scroll.documentVisibleRect.maxY, tree.document.frame.height, accuracy: 1, "末尾まで届く")
    XCTAssertEqual(
      tree.document.frame.height, CGFloat(tree.pane.tree.rows.count + 1) * Theme.Layout.editorRow,
      accuracy: 1, "末尾は最後の行の下の 1 行分の空き")
    tree.send(.leftMouseUp, at: end)
  }
}

extension SidebarScrollbarTests {
  func testTheTreeKeepsItsScrollPositionAcrossPanelChangesAndClosing() throws {
    let tree = try hostTree()
    tree.move(to: 100)
    XCTAssertTrue(try hitsThumb(tree.scroll), "スクロール直後のつまみの表示")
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
      XCTAssertFalse(try hitsThumb(active), "\(name)の後の位置復元では非表示")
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
    let initial = tree.scroll.documentVisibleRect.minY
    XCTAssertGreaterThan(initial, 0)
    XCTAssertFalse(try hitsThumb(tree.scroll), "選択行の初期表示では非表示")
    try wheel(1, at: tree.scroll.centerInWindow, in: tree.window)
    pumpMain(until: { tree.scroll.documentVisibleRect.minY < initial }, "ホイールの 1 ノッチ目で上へ移動")
    XCTAssertTrue(try hitsThumb(tree.scroll), "ホイールの 1 ノッチ目で表示")

    let bare = try hostTree()
    XCTAssertNil(bare.pane.tree.selected, "前提: 今の文書が無い")
    nextTurn()
    XCTAssertEqual(bare.scroll.documentVisibleRect.minY, 0, "今の文書が無ければ先頭から出す")
  }

  func testTheFirstScrollBeforeRestorationShowsTheThumbOnlyOnLiveScroll() throws {
    let tree = try hostTree()
    tree.move(to: 300)
    let pane = tree.pane
    pane.filesPanel = .search
    pumpMain(until: { pane.searchResults.window === tree.window }, "検索結果の一覧の表示")
    pane.showExplorer()
    pane.sideHost.layoutSubtreeIfNeeded()
    let scroll = try XCTUnwrap(scrollView(in: pane.sideHost))
    XCTAssertNotIdentical(scroll, tree.scroll)
    XCTAssertEqual(scroll.documentVisibleRect.minY, 0, "初期位置の復元前")
    scroll.contentView.scroll(to: NSPoint(x: 0, y: 12))
    scroll.reflectScrolledClipView(scroll.contentView)
    XCTAssertEqual(scroll.documentVisibleRect.minY, 12)
    XCTAssertFalse(try hitsThumb(scroll), "復元中の位置補正では非表示")
    NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
    XCTAssertTrue(try hitsThumb(scroll), "位置の変化に続いて操作の通知が届いた時点で表示")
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
    _ = try tree.tab.faces.editor.open(file, as: .pinned)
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
}
