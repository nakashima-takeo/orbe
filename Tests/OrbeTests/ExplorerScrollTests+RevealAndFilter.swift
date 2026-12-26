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
}
