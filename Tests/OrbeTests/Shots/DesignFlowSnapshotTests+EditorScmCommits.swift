import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// Changes のコミット差分・グラフタブ・変更タブ下部「未 push のコミット」の flow（fixture は `ScmFixtures.commitScene`、
/// Dark / Light 両外観、窓は見本と同じ 1440×1000）:
/// 0. 変更タブ＋下部「未 push のコミット」（見本 `01_changes_dark` / `02_changes_light` 照合）
/// 1. 「未 push のコミット」の先頭の行のメニュー（行に枠）
/// 2. グラフタブで 2 コミット同時展開＋マージコミット一覧（見本 `06_graph_commit_all` 照合）
/// 3. 選んでいないコミットの行のメニュー（行に枠）
/// 4. 子ファイル個別＋戻りボタン `<sha> 一覧`（見本 `07_graph_commit_single` 照合）
/// 5. 左列閉時 `<sha>（一覧）` の上のバーの今の項目と ⌘P ドロップダウン
/// 6. 左列閉時 `<sha> <ファイル名>` の上のバーの今の項目と ⌘P ドロップダウン
/// 7. 空コミット（「変更ファイルはありません」カード）
/// 8. 浅いクローン境界の取得不可コミット（理由＋「再読込」ボタン）
/// 9. `git fetch --unshallow` 後に「再読込」ボタン押下でコミット一覧へ復帰
extension DesignFlowSnapshotTests {
  func testEditorScmCommits() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal のデバイスが無い環境では面を作らない")
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try ScmFixtures.commitScene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    scene.scene.warmUp(size: NSSize(width: 1440, height: 1000))
    pumpMain(until: { scene.isReady }, "変更・未 push・グラフ 6 件が揃う")
    let pane = scene.pane
    Self.settleCommitFlow(pane)
    try shootCommitFlow(
      pane, name: "editor_scm_commits", dir: previewDir("flows"), appearances: [true, false],
      steps: commitFlowSteps(scene))
  }

  private static let mergeTargetFile = "Sources/Orbe/Features/Editor/ChangesStream.swift"

  private func commitFlowSteps(_ scene: ScmFixtures.CommitScene)
    -> [(label: String, action: () -> Void)]
  {
    graphNavigationSteps(scene) + closedSidebarSteps(scene) + edgeStateSteps(scene)
  }

  private func graphNavigationSteps(_ scene: ScmFixtures.CommitScene)
    -> [(label: String, action: () -> Void)]
  {
    let pane = scene.pane
    let panel = scene.panel
    var closeMenu: () -> Void = {}
    return [
      ("changes_unpushed", {}),
      ("changes_unpushed_menu", { closeMenu = self.openUnpushedMenu(pane) }),
      (
        "graph_merge_all",
        {
          closeMenu()
          pane.selectScmTab(.graph)
          pumpMain(
            until: {
              panel.tab == .graph && pane.commitDetails.detail(oid: scene.latestOid) != nil
                && panel.commitTree.expanded.contains(scene.latestOid)
            }, "先頭コミットが自動展開・確定する")
          guard let mergeRow = panel.commitTree.layout.index[.commit(oid: scene.mergeOid)] else {
            return XCTFail("マージコミットの行が無い")
          }
          panel.commitTree.click(mergeRow, in: panel.commitTree.layout)
          pumpMain(
            until: {
              pane.commitDetails.detail(oid: scene.mergeOid) != nil
                && panel.commitTree.expanded.contains(scene.latestOid)
                && panel.commitTree.expanded.contains(scene.mergeOid)
                && pane.diffList?.files.count == 2
            }, "2 コミット同時展開＋マージコミット一覧が揃う")
          Self.settleCommitFlow(pane)
        }
      ),
      (
        "graph_menu",
        {
          guard let row = panel.commitTree.layout.index[.commit(oid: scene.latestOid)] else {
            return XCTFail("先頭コミットの行が無い")
          }
          closeMenu = self.openMenu(pane.scmGraphList.list, row: row)
        }
      ),
      (
        "graph_commit_single",
        {
          closeMenu()
          let fileRow = CommitRowID.file(oid: scene.mergeOid, path: Self.mergeTargetFile)
          guard let index = panel.commitTree.layout.index[fileRow] else {
            return XCTFail("マージコミットの子ファイル行が無い")
          }
          panel.commitTree.click(index, in: panel.commitTree.layout)
          pumpMain(
            until: { pane.diff?.id.path == Self.mergeTargetFile }, "子ファイルの個別差分が開く")
          Self.settleCommitFlow(pane)
        }
      ),
    ]
  }

  /// 「未 push のコミット」の先頭の行の右クリックのメニューを開いた姿にする（→ `openMenu`）。
  private func openUnpushedMenu(_ pane: EditorPaneView) -> () -> Void {
    let rows = pane.scm.unpushedRows
    let first = NSPoint(x: rows.viewport.midX, y: rows.contentTop + rows.rowHeight / 2)
    guard let menu = pane.sideHost.menuAt(first) else {
      XCTFail("未 push のコミットの行のメニューが出ない")
      return {}
    }
    menu.delegate?.menuWillOpen?(menu)
    return { menu.delegate?.menuDidClose?(menu) }
  }

  private func closedSidebarSteps(_ scene: ScmFixtures.CommitScene)
    -> [(label: String, action: () -> Void)]
  {
    let pane = scene.pane
    return [
      (
        "closed_bar_list_picker",
        {
          guard let key = pane.diff?.id else { return XCTFail("個別の diff キーが無い") }
          pane.diffList?.header(of: key)?.zone(.pressed(DiffHeaderControl.back))
          pumpMain(
            until: { pane.diff == nil && pane.diffList?.files.count == 2 },
            "戻りボタンでマージコミット一覧へ戻る")
          pane.toggleSidebar()
          pumpMain(
            until: {
              pane.shell.currentItem == .list(.commit(oid: scene.mergeOid, origin: .changes))
                && pane.shell.canOpenItemList
            }, "左列閉時の今の項目がコミット一覧になる")
          pane.shell.toggleItemList()
          pumpMain(until: { pane.itemList.isOpen && pane.itemList.rowCount == 4 }, "⌘P が開く")
          Self.settleCommitFlow(pane)
        }
      ),
      (
        "closed_bar_single_picker",
        {
          guard let rows = pane.itemList.content?.rows,
            let targetIndex = (0..<rows.count).first(where: { index in
              (rows.id(at: index)?.base as? EditorDiff.Key)?.path == Self.mergeTargetFile
            }),
            let targetId = rows.id(at: targetIndex)
          else { return XCTFail("⌘P に子ファイル行が無い") }
          _ = pane.changedFilesList.itemListCommit(targetId)
          pane.itemList.close(.toggle)
          pumpMain(
            until: {
              pane.diff?.id.path == Self.mergeTargetFile
                && pane.shell.canOpenItemList
            }, "⌘P から子ファイル個別が開く")
          pane.shell.toggleItemList()
          pumpMain(until: { pane.itemList.isOpen }, "個別表示中の ⌘P が開く")
          Self.settleCommitFlow(pane)
        }
      ),
    ]
  }

  private func edgeStateSteps(_ scene: ScmFixtures.CommitScene)
    -> [(label: String, action: () -> Void)]
  {
    let pane = scene.pane
    let panel = scene.panel
    return [
      (
        "empty_commit",
        {
          if pane.itemList.isOpen { pane.itemList.close(.toggle) }
          if !pane.sidebar.isOpen { pane.toggleSidebar() }
          guard let row = panel.commitTree.layout.index[.commit(oid: scene.emptyOid)] else {
            return XCTFail("空コミット行が無い")
          }
          panel.commitTree.click(row, in: panel.commitTree.layout)
          pumpMain(
            until: {
              pane.commitDetails.detail(oid: scene.emptyOid)?.files.isEmpty == true
                && pane.diff == nil
                && pane.shownDiffList == .commit(oid: scene.emptyOid, origin: .changes)
            }, "空コミットの状態カードが揃う")
          Self.settleCommitFlow(pane)
        }
      ),
      (
        "shallow_unavailable",
        {
          guard let row = panel.commitTree.layout.index[.commit(oid: scene.shallowOid)] else {
            return XCTFail("浅い境界コミット行が無い")
          }
          panel.commitTree.click(row, in: panel.commitTree.layout)
          pumpMain(
            until: {
              pane.commitDetails.entries[scene.shallowOid] == .failed(.shallowParentMissing)
                && pane.shownDiffList == .commit(oid: scene.shallowOid, origin: .changes)
            }, "浅いクローン境界の取得不可カードが揃う")
          Self.settleCommitFlow(pane)
        }
      ),
      (
        "shallow_recovered",
        {
          do {
            try scene.scene.git(["fetch", "-q", "--unshallow"])
          } catch {
            return XCTFail("unshallow に失敗: \(error)")
          }
          pane.diffList?.lead?.zone(.pressed(CommitOverviewControl.reload))
          pumpMain(
            until: {
              pane.commitDetails.detail(oid: scene.shallowOid)?.files.map(\.path) == ["README.md"]
                && pane.diffList?.files.map(\.path) == ["README.md"]
            }, "再読込で浅い境界コミットの一覧へ復帰する")
          Self.settleCommitFlow(pane)
        }
      ),
    ]
  }

  private func shootCommitFlow(
    _ pane: EditorPaneView, name: String, dir: URL, appearances: [Bool],
    steps: [(label: String, action: () -> Void)]
  ) throws {
    for (idx, step) in steps.enumerated() {
      step.action()
      for dark in appearances {
        pane.window?.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        pane.layoutSubtreeIfNeeded()
        (pane.diffList?.stack as? MetalSurfaceStack)?.place.flush()
        let rep = try XCTUnwrap(pane.bitmapImageRepForCachingDisplay(in: pane.bounds))
        pane.cacheDisplay(in: pane.bounds, to: rep)
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let url = dir.appendingPathComponent(
          String(format: "%@_%02d_%@%@.png", name, idx, step.label, dark ? "" : "_light"))
        try data.write(to: url)
        print("[flow] wrote \(url.path)")
      }
    }
  }

  private static func settleCommitFlow(_ pane: EditorPaneView) {
    pumpMain(
      until: {
        guard let list = pane.diffList, !list.preparingScheduled else { return false }
        if case .commit? = pane.shownDiffList, !pane.isShownCommitListSettled { return false }
        let visible = list.stack.visibleSections.compactMap { $0.base as? EditorDiff.Key }
        return visible.allSatisfy {
          guard let diff = list.diff(of: $0) else { return false }
          return diff.content == .ready && diff.isCaughtUp
        }
      }, "コミット差分の区画が揃う")
    if let list = pane.diffList {
      for diff in list.prepared.values {
        diff.old?.waitUntilCaughtUp()
        diff.middle?.waitUntilCaughtUp()
        diff.newRevision?.waitUntilCaughtUp()
        diff.document?.waitUntilCaughtUp()
      }
      (list.stack as? MetalSurfaceStack)?.place.flush()
    }
    pane.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.15))
    (pane.diffList?.stack as? MetalSurfaceStack)?.place.flush()
  }
}
