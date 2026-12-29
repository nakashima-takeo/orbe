import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension ExplorerScrollTests {
  func testRevealingSelectionOnFirstShowAndAfterHidingCentersTheRowAndFollowsChains() throws {
    let (first, firstScroll) = try hostExplorer(folderCount: 40, opening: "d20/f.txt")
    pumpMain(
      until: { self.isCentered("d20/f.txt", in: firstScroll, tree: first.tree) },
      "初回表示では選択行を一覧の中ほどへ送る")

    let repo = try TempGitRepo()
    let root = URL(fileURLWithPath: repo.root)
    try makeDirectories(in: root, count: 40)
    try repo.write("d20/sub/leaf/x.txt", "x\n")
    let tab = WorkspaceTab.alone(cwd: repo.root, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    tab.group.editor.selectScreen(.files)
    let window = hostEditor(tab, width: 900, height: 240)
    let hosted = Hosted(dir: root, tab: tab, window: window)
    let initial = try XCTUnwrap(explorerScrollView(in: hosted.pane))
    pumpMain(
      until: {
        hosted.tree.rows.first { $0.id == "d20" }?.chain == ["d20", "d20/sub", "d20/sub/leaf"]
      }, "前提: 連なり行が揃う")

    let rebuilt = try hideAndShow(hosted, from: initial) {
      hosted.tree.toggle("d20")
      XCTAssertEqual(hosted.tree.selected, "d20/sub/leaf", "前提: 連なりの中の最も深いフォルダを選ぶ")
    }
    pumpMain(
      until: { self.isCentered("d20", in: rebuilt, tree: hosted.tree) },
      "隠れている間に連なりフォルダが選ばれたら、その連なりの行を中ほどへ送る")
  }

  func testClearingSelectionWhileVisibleAllowsReopeningTheSameFileWhileHiddenToRevealIt() throws {
    let (hosted, initial) = try hostExplorer(folderCount: 40, opening: "d20/f.txt")
    pumpMain(
      until: { self.isCentered("d20/f.txt", in: initial, tree: hosted.tree) },
      "前提: 選択行が中ほどに出る")
    scroll(initial, to: 20)

    let outside = try caseFile("outside.txt", "out")
    _ = try hosted.tab.group.editor.open(outside, as: .pinned)
    pumpMain(until: { hosted.tree.selected == nil }, "前提: 根の外を開いて選択が外れる")
    flush(hosted.window)

    let rebuilt = try hideAndShow(hosted, from: initial) {
      _ = try hosted.tab.group.editor.open(
        hosted.dir.appendingPathComponent("d20/f.txt"), as: .pinned)
      XCTAssertEqual(hosted.tree.selected, "d20/f.txt")
    }
    pumpMain(
      until: { self.isCentered("d20/f.txt", in: rebuilt, tree: hosted.tree) },
      "選択が外れた後に隠蔽中で同じファイルを再び開くと、前の位置 20 ではなく中ほどへ送る")
  }

  func testSelectingWhileVisibleScrollsMinimallyAndLeavesAlreadyVisibleRowsAlone() throws {
    let (hosted, scrollView) = try hostExplorer(
      folderCount: 40, files: ["d00/a.txt", "d06/b.txt", "d30/c.txt"])
    scroll(scrollView, to: 100)
    XCTAssertEqual(scrollView.documentVisibleRect.minY, 100, accuracy: 1, "前提: 途中位置に居る")

    hosted.pane.shell.open(hosted.dir.appendingPathComponent("d06/b.txt"), .preview)
    pumpMain(until: { hosted.tree.selected == "d06/b.txt" }, "前提: 既に見えている行を選ぶ")
    flush(hosted.window)
    nextTurn()
    XCTAssertEqual(
      scrollView.documentVisibleRect.minY, 100, accuracy: 1,
      "すでに可視範囲内にある行への選択変更ではスクロール位置を動かさない")

    hosted.pane.shell.open(hosted.dir.appendingPathComponent("d30/c.txt"), .preview)
    pumpMain(
      until: {
        guard let rect = self.rowRect(of: "d30/c.txt", in: hosted.tree) else { return false }
        let visible = scrollView.documentVisibleRect
        return rect.minY >= visible.minY && rect.maxY <= visible.maxY
      }, "画面下の行が可視位置へ送られる")
    let lowerRect = try XCTUnwrap(rowRect(of: "d30/c.txt", in: hosted.tree))
    XCTAssertEqual(
      lowerRect.maxY, scrollView.documentVisibleRect.maxY, accuracy: Theme.Layout.editorRow,
      "表示中の選択変更は中ほどではなく下端へ最小移動する")

    hosted.pane.shell.open(hosted.dir.appendingPathComponent("d00/a.txt"), .preview)
    pumpMain(
      until: {
        guard let rect = self.rowRect(of: "d00/a.txt", in: hosted.tree) else { return false }
        let visible = scrollView.documentVisibleRect
        return rect.minY >= visible.minY && rect.maxY <= visible.maxY
      }, "画面上の行が可視位置へ送られる")
    let upperRect = try XCTUnwrap(rowRect(of: "d00/a.txt", in: hosted.tree))
    XCTAssertEqual(
      upperRect.minY, scrollView.documentVisibleRect.minY, accuracy: Theme.Layout.editorRow,
      "画面上の行は上端へ最小移動する")
  }

  func testFilterResultChangeResetsToTopAndFilteredPositionSurvivesHiding() throws {
    let files = (0..<40).map { String(format: "d%02d/item%02d.txt", $0, $0) }
    let (hosted, initial) = try hostExplorer(folderCount: 40, files: files)
    hosted.tree.setFilterText("item")
    pumpMain(
      until: {
        hosted.tree.filter.shown?.text == "item"
          && hosted.tree.rows.contains { $0.name == "item00.txt" }
          && (initial.documentView?.frame.height ?? 0) > initial.documentVisibleRect.height * 2
      }, "前提: 絞り込み結果が溢れる")
    flush(hosted.window)
    nextTurn()

    scroll(initial, to: 100)
    let rebuilt = try hideAndShow(hosted, from: initial)
    pumpMain(
      until: { abs(rebuilt.documentVisibleRect.minY - 100) <= 1 },
      "絞り込み中のスクロール位置もパネル切替から戻る")

    hosted.tree.setFilterText("item2")
    pumpMain(
      until: {
        hosted.tree.filter.shown?.text == "item2" && rebuilt.documentVisibleRect.minY == 0
      }, "絞り込み結果が替わったら一覧の先頭へ送る")
  }

  func testClearingFilterAndRenamingDuringFilterCenterTheTargetRow() throws {
    let (hosted, scrollView) = try hostExplorer(
      folderCount: 40, files: ["d00/alpha.txt", "d20/target.txt"], opening: "d20/target.txt")
    pumpMain(
      until: { self.isCentered("d20/target.txt", in: scrollView, tree: hosted.tree) },
      "前提: 選択行が中ほどに出る")

    hosted.tree.setFilterText("alpha")
    pumpMain(
      until: {
        hosted.tree.filter.shown?.text == "alpha" && scrollView.documentVisibleRect.minY == 0
      }, "前提: 絞り込みで先頭へ移る")

    hosted.tree.setFilterText("")
    pumpMain(
      until: { self.isCentered("d20/target.txt", in: scrollView, tree: hosted.tree) },
      "絞り込みを解くと選択行を一覧の中ほどへ送る")

    hosted.tree.setFilterText("target")
    pumpMain(
      until: {
        hosted.tree.filter.shown?.text == "target" && scrollView.documentVisibleRect.minY == 0
      }, "前提: 対象を絞り込んで先頭に居る")

    hosted.tree.beginRename("d20/target.txt", isDirectory: false)
    let inputID = try XCTUnwrap(hosted.tree.input.map(FileTree.inputRowID))
    pumpMain(
      until: { self.isCentered(inputID, in: scrollView, tree: hosted.tree) },
      "絞り込み中に名前の変更を始めると絞り込みを解き、入力行を一覧の中ほどへ送る")
  }

  func testClearingSelectionWhileHiddenAtTopSyncsScrolledSelectionWithoutScrolling() throws {
    let (hosted, initial) = try hostExplorer(folderCount: 40, opening: "d20/f.txt")
    pumpMain(
      until: { self.isCentered("d20/f.txt", in: initial, tree: hosted.tree) },
      "前提: 選択行が中ほどに出る")
    scroll(initial, to: 0)
    XCTAssertEqual(initial.documentVisibleRect.minY, 0, "前提: 先頭へ戻す")

    let outside = try caseFile("outside-top.txt", "out")
    let cleared = try hideAndShow(hosted, from: initial) {
      _ = try hosted.tab.group.editor.open(outside, as: .pinned)
      XCTAssertNil(hosted.tree.selected, "前提: 隠蔽中に根の外を開いて選択が外れる")
    }
    pumpMain(
      until: {
        guard let document = cleared.documentView else { return false }
        return document.frame.height > cleared.documentVisibleRect.height * 2
      }, "前提: 先頭のまま再表示されたツリーが溢れる")
    flush(hosted.window)
    nextTurn()
    XCTAssertEqual(cleared.documentVisibleRect.minY, 0, "前提: スクロールせずに先頭に留まる")

    let reopened = try hideAndShow(hosted, from: cleared) {
      _ = try hosted.tab.group.editor.open(
        hosted.dir.appendingPathComponent("d20/f.txt"), as: .pinned)
      XCTAssertEqual(hosted.tree.selected, "d20/f.txt")
    }
    pumpMain(
      until: { self.isCentered("d20/f.txt", in: reopened, tree: hosted.tree) },
      "先頭で隠蔽中に選択が外れ、スクロールせず再隠蔽して同じファイルを開き直すと中ほどへ送る")
  }

  func testClearingSelectionWhileVisibleCancelsPendingSelectionReveal() throws {
    let (hosted, scrollView) = try hostExplorer(folderCount: 40, files: ["d30/c.txt"])
    XCTAssertEqual(scrollView.documentVisibleRect.minY, 0, "前提: 先頭にいる")

    let outside = try caseFile("outside-cancel.txt", "out")
    _ = try hosted.tab.group.editor.open(
      hosted.dir.appendingPathComponent("d30/c.txt"), as: .pinned)
    hosted.pane.sideHost.layoutSubtreeIfNeeded()
    XCTAssertEqual(hosted.tree.selected, "d30/c.txt", "前提: 画面外行が選ばれる")
    XCTAssertEqual(scrollView.documentVisibleRect.minY, 0, "前提: 保留移動の適用前である")

    _ = try hosted.tab.group.editor.open(outside, as: .pinned)
    hosted.pane.sideHost.layoutSubtreeIfNeeded()
    XCTAssertNil(hosted.tree.selected, "前提: 保留適用前に選択が外れる")

    nextTurn()
    flush(hosted.window)
    nextTurn()
    XCTAssertEqual(
      scrollView.documentVisibleRect.minY, 0,
      "選択解除で保留中の選択移動が取り消され、解除済みの行へ送られない")
  }

  private func hostUnloadedExplorerOnTabFace(
    in dir: URL, opening: String?
  ) throws -> (WorkspaceTab, NSWindow) {
    let tab = WorkspaceTab.alone(cwd: dir.path, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    if let opening {
      _ = try tab.group.editor.open(dir.appendingPathComponent(opening), as: .pinned)
    }
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 240),
      styleMask: [.borderless], backing: .buffered, defer: false)
    holdUntilTestEnds(window)
    window.contentView = tab.group.view
    tab.group.view.show(.tab, animated: false)
    tab.group.view.layoutSubtreeIfNeeded()
    flush(window)
    nextTurn()
    return (tab, window)
  }

  func testSelectionChangeBeforeInitialLoadStillCentersOnFirstShow() throws {
    let dir = TestScratch.caseDir.appendingPathComponent("unloaded-change-\(UUID().uuidString)")
    try makeDirectories(in: dir, count: 40)
    let firstFile = dir.appendingPathComponent("d05/a.txt")
    let secondFile = dir.appendingPathComponent("d25/b.txt")
    try "a\n".write(to: firstFile, atomically: true, encoding: .utf8)
    try "b\n".write(to: secondFile, atomically: true, encoding: .utf8)

    for initialOpening in [nil, "d05/a.txt"] as [String?] {
      for flushBeforeShow in [true, false] {
        let (tab, window) = try hostUnloadedExplorerOnTabFace(in: dir, opening: initialOpening)
        let pane = tab.group.view.editor
        XCTAssertNotNil(explorerScrollView(in: pane), "前提: エクスプローラーが未読込のままマウントされている")
        XCTAssertFalse(pane.tree.hasLoadedEntries, "前提: 端末面の間は一覧を読み込まない")

        _ = try tab.group.editor.open(secondFile, as: .pinned)
        if flushBeforeShow {
          flush(window)
          nextTurn()
          XCTAssertFalse(pane.tree.hasLoadedEntries, "前提: 選択変更後もまだ未読込")
        }

        tab.group.view.show(.editor, animated: false)
        XCTAssertTrue(pane.tree.hasLoadedEntries, "前提: エディター面の表示で同期的に一覧を読み込む")
        tab.group.view.layoutSubtreeIfNeeded()
        pumpMain(
          until: {
            guard pane.tree.hasLoadedEntries,
              let scroll = self.explorerScrollView(in: pane)
            else { return false }
            return self.isCentered("d25/b.txt", in: scroll, tree: pane.tree)
          }, "未読込の間に選択が付いた・替わった場合も初回表示で中ほどへ送られる")
      }
    }
  }
}
