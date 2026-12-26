import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class ExplorerScrollTests: OrbeTestCase {
  @MainActor
  struct Hosted {
    let dir: URL
    let tab: WorkspaceTab
    let window: NSWindow
    var pane: EditorPaneView { tab.group.view.editor }
    var tree: FileTree { pane.tree }
  }

  func makeDirectories(in dir: URL, count: Int, prefix: String = "d") throws {
    for index in 0..<count {
      try FileManager.default.createDirectory(
        at: dir.appendingPathComponent(String(format: "\(prefix)%02d", index)),
        withIntermediateDirectories: true)
    }
  }

  func explorerScrollView(in pane: EditorPaneView) -> NSScrollView? {
    guard let scroll = scrollView(in: pane.sideHost) else { return nil }
    let lists: [NSScrollView] = [
      pane.searchResults, pane.scmList, pane.scmGraphList, pane.pullRequestList,
      pane.pullRequestCommitList,
    ]
    return lists.contains(where: { $0 === scroll }) ? nil : scroll
  }

  func hostExplorer(
    folderCount: Int = 40, files: [String] = [], opening: String? = nil, height: CGFloat = 240,
    offscreen: Bool = false
  ) throws -> (Hosted, NSScrollView) {
    let dir = TestScratch.caseDir.appendingPathComponent("tree-\(UUID().uuidString)")
    try makeDirectories(in: dir, count: folderCount)
    for path in files {
      let url = dir.appendingPathComponent(path)
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try "x\n".write(to: url, atomically: true, encoding: .utf8)
    }
    let tab = WorkspaceTab.alone(cwd: dir.path, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    if let opening {
      let url = dir.appendingPathComponent(opening)
      if !FileManager.default.fileExists(atPath: url.path) {
        try FileManager.default.createDirectory(
          at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "x\n".write(to: url, atomically: true, encoding: .utf8)
      }
      _ = try tab.group.editor.open(url, as: .pinned)
    }
    let window = hostEditor(tab, width: 900, height: height)
    if offscreen { placeOffscreen(window) }
    let hosted = Hosted(dir: dir, tab: tab, window: window)
    let scroll = try XCTUnwrap(explorerScrollView(in: hosted.pane))
    let document = try XCTUnwrap(scroll.documentView)
    pumpMain(until: { document.frame.height > scroll.documentVisibleRect.height * 2 }, "ツリーが溢れる")
    return (hosted, scroll)
  }

  func scroll(_ scrollView: NSScrollView, to y: CGFloat) {
    scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
    scrollView.reflectScrolledClipView(scrollView.contentView)
  }

  func rowRect(of id: String, in tree: FileTree) -> NSRect? {
    guard let index = tree.rows.firstIndex(where: { $0.id == id }) else { return nil }
    let rowHeight = Theme.Layout.editorRow
    return NSRect(x: 0, y: CGFloat(index) * rowHeight, width: 1, height: rowHeight)
  }

  func isCentered(_ id: String, in scroll: NSScrollView, tree: FileTree) -> Bool {
    guard let rect = rowRect(of: id, in: tree) else { return false }
    let visible = scroll.documentVisibleRect
    return abs(rect.midY - visible.midY) <= Theme.Layout.editorRow
  }

  func hideAndShow(
    _ hosted: Hosted, from previous: NSScrollView, whileHidden: () throws -> Void = {}
  ) throws -> NSScrollView {
    hosted.pane.filesPanel = .search
    pumpMain(until: { self.explorerScrollView(in: hosted.pane) == nil }, "ツリーが外れる")
    try whileHidden()
    hosted.pane.showExplorer()
    pumpMain(
      until: {
        guard let next = self.explorerScrollView(in: hosted.pane), next !== previous else {
          return false
        }
        return next.documentView != nil
      }, "ツリーが作り直される")
    return try XCTUnwrap(explorerScrollView(in: hosted.pane))
  }

  func testHiddenTreeClampsRestoredOffsetWhenShortenedAndResetsWhenItFits() throws {
    let (hosted, initial) = try hostExplorer(folderCount: 40)
    scroll(initial, to: 350)
    XCTAssertEqual(initial.documentVisibleRect.minY, 350, accuracy: 1, "前提: 深い位置へ送る")

    let shortened = try hideAndShow(hosted, from: initial) {
      for index in 20..<40 {
        try FileManager.default.removeItem(
          at: hosted.dir.appendingPathComponent(String(format: "d%02d", index)))
      }
      hosted.tree.reload("")
    }
    pumpMain(
      until: {
        guard let document = shortened.documentView else { return false }
        let visible = shortened.documentVisibleRect
        return visible.minY < 350 && abs(visible.maxY - document.frame.height) <= 1
      }, "短くなって元の位置が末尾を超えるときは末尾へ収まる")

    scroll(shortened, to: 20)
    let afterClamp = try hideAndShow(hosted, from: shortened)
    pumpMain(
      until: { abs(afterClamp.documentVisibleRect.minY - 20) <= 1 },
      "末尾へ収めた後も新しいスクロール位置が保存・復元される")

    scroll(afterClamp, to: 100)
    let fitted = try hideAndShow(hosted, from: afterClamp) {
      for index in 3..<20 {
        try FileManager.default.removeItem(
          at: hosted.dir.appendingPathComponent(String(format: "d%02d", index)))
      }
      hosted.tree.reload("")
    }
    nextTurn()
    XCTAssertEqual(fitted.documentVisibleRect.minY, 0, "中身が収まる長さなら先頭から出す")

    try makeDirectories(in: hosted.dir, count: 30)
    hosted.tree.reload("")
    pumpMain(
      until: {
        guard let document = fitted.documentView else { return false }
        return document.frame.height > fitted.documentVisibleRect.height * 2
      }, "再び溢れる")
    nextTurn()
    XCTAssertEqual(fitted.documentVisibleRect.minY, 0, "収まった後に再び伸びても昔の古い位置へ戻らない")
  }

  func testUnloadedTreeRevealsPendingSelectionOnceEntriesLoad() throws {
    let dir = TestScratch.caseDir.appendingPathComponent("unloaded-\(UUID().uuidString)")
    try makeDirectories(in: dir, count: 40)
    let file = dir.appendingPathComponent("d20/f.txt")
    try "x\n".write(to: file, atomically: true, encoding: .utf8)
    let tab = WorkspaceTab.alone(cwd: dir.path, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    _ = try tab.group.editor.open(file, as: .pinned)
    let pane = tab.group.view.editor
    XCTAssertEqual(pane.tree.selected, "d20/f.txt", "前提: 文書が選ばれている")
    XCTAssertFalse(pane.tree.hasLoadedEntries, "前提: まだ一覧を読み込んでいない")

    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 240),
      styleMask: [.borderless], backing: .buffered, defer: false)
    holdUntilTestEnds(window)
    window.contentView = tab.group.view
    tab.group.view.show(.tab, animated: false)
    tab.group.view.layoutSubtreeIfNeeded()
    flush(window)
    nextTurn()
    XCTAssertFalse(pane.tree.hasLoadedEntries, "前提: 端末面の間は一覧を読み込まない")

    tab.group.view.show(.editor, animated: false)
    tab.group.view.layoutSubtreeIfNeeded()
    pumpMain(
      until: {
        guard pane.tree.hasLoadedEntries, let scroll = self.explorerScrollView(in: pane) else {
          return false
        }
        return self.isCentered("d20/f.txt", in: scroll, tree: pane.tree)
      }, "一覧を読み込んだ後に選択行が中ほどへ送られる")
  }

  func testWindowDetachAndReattachKeepScrollSavingWorking() throws {
    let (hosted, initial) = try hostExplorer(folderCount: 40)
    scroll(initial, to: 140)
    hosted.tab.group.view.show(.tab, animated: false)
    hosted.tab.group.view.layoutSubtreeIfNeeded()
    hosted.tab.group.view.show(.editor, animated: false)
    hosted.tab.group.view.layoutSubtreeIfNeeded()
    nextTurn()
    XCTAssertEqual(initial.documentVisibleRect.minY, 140, accuracy: 1, "面を閉じて開き直しても位置を保つ")

    hosted.window.contentView = nil
    nextTurn()
    hosted.window.contentView = hosted.tab.group.view
    hosted.tab.group.view.layoutSubtreeIfNeeded()
    flush(hosted.window)

    let reattached = try XCTUnwrap(explorerScrollView(in: hosted.pane))
    scroll(reattached, to: 120)
    let rebuilt = try hideAndShow(hosted, from: reattached)
    pumpMain(
      until: { abs(rebuilt.documentVisibleRect.minY - 120) <= 1 },
      "窓から外れて戻った後のスクロールも隠蔽・再表示で復元される")
  }

  func testChangingRootStartsAtTopAndTracksNewTreeScrollIndependently() throws {
    let (hosted, initial) = try hostExplorer(folderCount: 40)
    scroll(initial, to: 140)

    let other = TestScratch.caseDir.appendingPathComponent("other-\(UUID().uuidString)")
    try makeDirectories(in: other, count: 40, prefix: "b")
    hosted.pane.setRoot(other.path)
    pumpMain(
      until: {
        guard hosted.tree.rows.first?.name == "b00",
          let scroll = self.explorerScrollView(in: hosted.pane),
          scroll !== initial,
          let document = scroll.documentView
        else { return false }
        return document.frame.height > scroll.documentVisibleRect.height * 2
      }, "新しい根のツリーが作り直される")
    let nextTree = try XCTUnwrap(explorerScrollView(in: hosted.pane))
    nextTurn()
    XCTAssertEqual(nextTree.documentVisibleRect.minY, 0, "新しい根は旧根の位置を引き継がず先頭から出す")

    scroll(nextTree, to: 90)
    let rebuilt = try hideAndShow(hosted, from: nextTree)
    pumpMain(
      until: { abs(rebuilt.documentVisibleRect.minY - 90) <= 1 },
      "新しい根のスクロール位置を独立に保存・復元する")
  }

  func testUserScrollCancelsPendingRestoreWithoutPullingBack() throws {
    let (hosted, initial) = try hostExplorer(folderCount: 40, offscreen: true)
    scroll(initial, to: 300)

    hosted.pane.filesPanel = .search
    pumpMain(until: { self.explorerScrollView(in: hosted.pane) == nil }, "ツリーが外れる")
    hosted.pane.showExplorer()
    hosted.pane.sideHost.layoutSubtreeIfNeeded()
    let liveCancelled = try XCTUnwrap(explorerScrollView(in: hosted.pane))
    XCTAssertNotIdentical(liveCancelled, initial, "前提: 再表示で同期的に新しいスクロールビューが作られる")
    XCTAssertEqual(liveCancelled.documentVisibleRect.minY, 0, "前提: 保留移動の適用前である")
    NotificationCenter.default.post(
      name: NSScrollView.willStartLiveScrollNotification, object: liveCancelled)
    nextTurn()
    flush(hosted.window)
    nextTurn()
    XCTAssertEqual(
      liveCancelled.documentVisibleRect.minY, 0,
      "ライブスクロール開始で保留復元が取り消され 300 へ引き戻されない")

    scroll(liveCancelled, to: 300)
    hosted.pane.filesPanel = .search
    pumpMain(until: { self.explorerScrollView(in: hosted.pane) == nil }, "ツリーが外れる")
    hosted.pane.showExplorer()
    hosted.pane.sideHost.layoutSubtreeIfNeeded()
    let wheelCancelled = try XCTUnwrap(explorerScrollView(in: hosted.pane))
    XCTAssertEqual(wheelCancelled.documentVisibleRect.minY, 0, "前提: 保留移動の適用前である")
    let wheel = try XCTUnwrap(
      CGEvent(
        scrollWheelEvent2Source: SyntheticInput.source, units: .line, wheelCount: 1, wheel1: -2,
        wheel2: 0, wheel3: 0))
    let center = wheelCancelled.convert(
      NSPoint(x: wheelCancelled.bounds.midX, y: wheelCancelled.bounds.midY), to: nil)
    let flip = NSScreen.screens.first?.frame.height ?? 0
    wheel.location = CGPoint(x: center.x, y: flip - center.y)
    hosted.window.sendEvent(try XCTUnwrap(NSEvent(cgEvent: wheel)))
    pumpMain(until: { wheelCancelled.documentVisibleRect.minY > 0 }, "ホイールでツリーが動く")
    let userY = wheelCancelled.documentVisibleRect.minY
    XCTAssertLessThan(userY, 150, "前提: ユーザー操作の位置は 300 より浅い")
    nextTurn()
    flush(hosted.window)
    nextTurn()
    XCTAssertEqual(
      wheelCancelled.documentVisibleRect.minY, userY, accuracy: 1,
      "ホイール操作後は古い保留復元 300 へ引き戻されない（操作しない場合の復元は SidebarScrollbarTests が担保する）")
  }
}
