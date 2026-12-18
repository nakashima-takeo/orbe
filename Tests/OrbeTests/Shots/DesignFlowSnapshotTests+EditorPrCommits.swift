import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// PR のコミットタブとタブ往復の flow（fixture は `PrFixtures.commitScene`、Dark / Light 両外観、窓 1440×1000）:
/// 0. PR コミット一覧（2 コミット同時展開・マージコミット概要と注記・未 push 札なし・ref 札なし）
/// 1. 子ファイル個別＋戻りボタン `<sha> 一覧`（右寄せ「開く」）
/// 2. 空コミット（「変更ファイルはありません」カード）
/// 3. 手元に無いコミット（理由＋「再読込」ボタン）
/// 4. 左列閉時・取得不可コミットの今の項目と ⌘P（「PR の概要へ戻る」1 行表示）
/// 5. 手元リポジトリへ fetch 後に「再読込」ボタン押下でコミット一覧へ復帰
/// 6. 左列閉時・変更ファイルありコミット一覧の今の項目と ⌘P（「PR の概要へ戻る」＋コミット親＋子ファイル）
/// 7. 左列閉時・子ファイル個別の今の項目と ⌘P（子ファイル選択状態）
/// 8. 250 件超過注記（「古いコミット 12 件は表示していません」＋直下先頭コミットの点の上側縦線）
/// 9. 「変更ファイル」↔「コミット」タブ往復後の状態保持（PR 概要一覧へ戻った姿）
extension DesignFlowSnapshotTests {
  func testEditorPrCommits() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal のデバイスが無い環境では面を作らない")
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try PrFixtures.commitScene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    scene.warmUp(size: NSSize(width: 1440, height: 1000))
    pumpMain(until: { scene.isReady }, "PR の中身とコミット 4 件が揃う")

    let pane = scene.pane
    pumpMain(
      until: { pane.diffList != nil && scene.isDiffReady },
      "初期の PR 概要一覧が揃う")
    // タブ往復の状態保持を確かめるため、概要一覧側で 1 区画の折りたたみ状態を変えておく。
    let overviewList = try XCTUnwrap(pane.diffList)
    let keptFile = try XCTUnwrap(
      overviewList.files.first { $0.path == "Sources/Orbe/App/Layout/AppShell.swift" })
    overviewList.setCollapsed(true, of: keptFile)
    Self.settlePrCommitFlow(pane)

    try shootPrCommitFlow(
      pane, name: "editor_pr_commits", dir: previewDir("flows"), appearances: [true, false],
      steps: prCommitFlowSteps(scene, overviewList: overviewList, keptFile: keptFile))
  }

  private static let prMergeTargetFile = "Sources/Orbe/Features/Editor/ChangesStream.swift"

  private func prCommitFlowSteps(
    _ scene: PrFixtures.CommitScene, overviewList: EditorDiffList, keptFile: EditorDiff.Key
  ) -> [(label: String, action: () -> Void)] {
    prCommitNavigationSteps(scene)
      + prCommitUnavailableSteps(scene)
      + prCommitRecoverySteps(scene)
      + prCommitPickerSteps(scene)
      + prCommitNoteAndRoundtripSteps(scene, overviewList: overviewList, keptFile: keptFile)
  }

  private func prCommitNavigationSteps(_ scene: PrFixtures.CommitScene)
    -> [(label: String, action: () -> Void)]
  {
    let pane = scene.pane
    let panel = scene.panel
    return [
      (
        "commits_merge_all",
        {
          pane.selectPullRequestTab(.commits)
          pumpMain(
            until: {
              panel.tab == .commits && pane.commitDetails.detail(oid: scene.normalOid) != nil
                && panel.commitTree.expanded.contains(scene.normalOid)
            }, "先頭コミットが自動展開・確定する")
          guard let mergeRow = panel.commitTree.layout.index[.commit(oid: scene.mergeOid)] else {
            return XCTFail("マージコミットの行が無い")
          }
          panel.commitTree.click(mergeRow, in: panel.commitTree.layout)
          pumpMain(
            until: {
              pane.commitDetails.detail(oid: scene.mergeOid) != nil
                && panel.commitTree.expanded.contains(scene.normalOid)
                && panel.commitTree.expanded.contains(scene.mergeOid)
                && pane.diffList?.files.count == 2
            }, "2 コミット同時展開＋マージコミット一覧が揃う")
          Self.settlePrCommitFlow(pane)
        }
      ),
      (
        "commit_single",
        {
          let fileRow = CommitRowID.file(oid: scene.mergeOid, path: Self.prMergeTargetFile)
          guard let index = panel.commitTree.layout.index[fileRow] else {
            return XCTFail("マージコミットの子ファイル行が無い")
          }
          panel.commitTree.click(index, in: panel.commitTree.layout)
          pumpMain(
            until: { pane.diff?.id.path == Self.prMergeTargetFile }, "子ファイルの個別差分が開く")
          Self.settlePrCommitFlow(pane)
        }
      ),
    ]
  }

  private func prCommitUnavailableSteps(_ scene: PrFixtures.CommitScene)
    -> [(label: String, action: () -> Void)]
  {
    let pane = scene.pane
    let panel = scene.panel
    return [
      (
        "empty_commit",
        {
          guard let row = panel.commitTree.layout.index[.commit(oid: scene.emptyOid)] else {
            return XCTFail("空コミット行が無い")
          }
          panel.commitTree.click(row, in: panel.commitTree.layout)
          pumpMain(
            until: {
              pane.commitDetails.detail(oid: scene.emptyOid)?.files.isEmpty == true
                && pane.diff == nil
                && Self.showsPrCommitList(pane, oid: scene.emptyOid)
            }, "空コミットの状態カードが揃う")
          Self.settlePrCommitFlow(pane)
        }
      ),
      (
        "missing_unavailable",
        {
          guard let row = panel.commitTree.layout.index[.commit(oid: scene.missingOid)] else {
            return XCTFail("手元に無いコミット行が無い")
          }
          panel.commitTree.click(row, in: panel.commitTree.layout)
          pumpMain(
            until: {
              pane.commitDetails.entries[scene.missingOid] == .failed(.commitMissing)
                && pane.diff == nil
                && Self.showsPrCommitList(pane, oid: scene.missingOid)
            }, "手元に無いコミットの取得不可カードが揃う")
          Self.settlePrCommitFlow(pane)
        }
      ),
    ]
  }

  private func prCommitRecoverySteps(_ scene: PrFixtures.CommitScene)
    -> [(label: String, action: () -> Void)]
  {
    let pane = scene.pane
    return [
      (
        "closed_bar_unavailable_picker",
        {
          pane.toggleSidebar()
          pumpMain(
            until: { !pane.sidebar.isOpen && pane.shell.canOpenItemList },
            "左列閉時でも取得不可コミットで ⌘P を開ける")
          pane.shell.toggleItemList()
          pumpMain(
            until: { pane.itemList.isOpen && pane.itemList.rowCount == 1 },
            "取得不可時の ⌘P が「PR の概要へ戻る」1 行で開く")
          Self.settlePrCommitFlow(pane)
        }
      ),
      (
        "missing_recovered",
        {
          if pane.itemList.isOpen { pane.itemList.close(.toggle) }
          if !pane.sidebar.isOpen { pane.toggleSidebar() }
          do {
            try scene.fetchMissing()
          } catch {
            return XCTFail("missingOid の fetch に失敗: \(error)")
          }
          pane.diffList?.lead?.zone(.pressed(CommitOverviewControl.reload))
          pumpMain(
            until: {
              pane.commitDetails.detail(oid: scene.missingOid)?.files.map(\.path) == ["README.md"]
                && pane.diffList?.files.map(\.path) == ["README.md"]
            }, "再読込で手元に無いコミットの一覧へ復帰する")
          Self.settlePrCommitFlow(pane)
        }
      ),
    ]
  }

  private func prCommitPickerSteps(_ scene: PrFixtures.CommitScene)
    -> [(label: String, action: () -> Void)]
  {
    let pane = scene.pane
    let panel = scene.panel
    return [
      (
        "closed_bar_list_picker",
        {
          guard let mergeRow = panel.commitTree.layout.index[.commit(oid: scene.mergeOid)] else {
            return XCTFail("マージコミットの行が無い")
          }
          panel.commitTree.click(mergeRow, in: panel.commitTree.layout)
          pumpMain(
            until: {
              pane.diff == nil && Self.showsPrCommitList(pane, oid: scene.mergeOid)
                && pane.diffList?.files.count == 2
            }, "マージコミット一覧へ切り替わる")
          pane.toggleSidebar()
          pumpMain(
            until: { !pane.sidebar.isOpen && pane.shell.canOpenItemList },
            "左列閉時の今の項目がコミット一覧になる")
          pane.shell.toggleItemList()
          pumpMain(
            until: { pane.itemList.isOpen && pane.itemList.rowCount == 5 },
            "変更ファイルあり時の ⌘P が「PR の概要へ戻る」＋親＋見出し＋子 2 件で開く")
          Self.settlePrCommitFlow(pane)
        }
      ),
      (
        "closed_bar_single_picker",
        {
          guard let rows = pane.itemList.content?.rows,
            let targetIndex = (0..<rows.count).first(where: { index in
              (rows.id(at: index)?.base as? EditorDiff.Key)?.path == Self.prMergeTargetFile
            }),
            let targetId = rows.id(at: targetIndex)
          else { return XCTFail("⌘P に子ファイル行が無い") }
          _ = pane.changedFilesList.itemListCommit(targetId)
          pane.itemList.close(.toggle)
          pumpMain(
            until: { pane.diff?.id.path == Self.prMergeTargetFile && pane.shell.canOpenItemList },
            "⌘P から子ファイル個別が開く")
          pane.shell.toggleItemList()
          pumpMain(
            until: { pane.itemList.isOpen && pane.itemList.rowCount == 5 },
            "個別表示中の ⌘P が開く")
          Self.settlePrCommitFlow(pane)
        }
      ),
    ]
  }

  private func prCommitNoteAndRoundtripSteps(
    _ scene: PrFixtures.CommitScene, overviewList: EditorDiffList, keptFile: EditorDiff.Key
  ) -> [(label: String, action: () -> Void)] {
    let pane = scene.pane
    let panel = scene.panel
    return [
      (
        "older_commits_note",
        {
          if pane.itemList.isOpen { pane.itemList.close(.toggle) }
          if !pane.sidebar.isOpen { pane.toggleSidebar() }
          if let key = pane.diff?.id {
            pane.diffList?.header(of: key)?.zone(.pressed(DiffHeaderControl.back))
            pumpMain(
              until: { pane.diff == nil && Self.showsPrCommitList(pane, oid: scene.mergeOid) },
              "戻りボタンでマージコミット一覧へ戻る")
          }
          scene.setHiddenOlderCommits(12)
          pumpMain(
            until: {
              panel.commitTree.leadingNote == .olderCommits(12)
                && panel.commitTree.layout.items.first == .leadingNote(.olderCommits(12))
            }, "250 件超過注記がコミット列の先頭に出る")
          Self.settlePrCommitFlow(pane)
        }
      ),
      (
        "tab_roundtrip_overview",
        {
          pane.selectPullRequestTab(.files)
          pumpMain(
            until: {
              panel.tab == .files && pane.diff == nil && pane.diffList === overviewList
                && overviewList.isCollapsed(keptFile) && scene.isDiffReady
            }, "変更ファイルタブへ戻って PR 概要一覧の保持状態が復元される")
          Self.settlePrCommitFlow(pane)
        }
      ),
    ]
  }

  private static func showsPrCommitList(_ pane: EditorPaneView, oid: String) -> Bool {
    guard case .commit(let shown, origin: .pullRequest)? = pane.shownDiffList else { return false }
    return shown == oid
  }

  private func shootPrCommitFlow(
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

  private static func settlePrCommitFlow(_ pane: EditorPaneView) {
    pumpMain(
      until: {
        guard let list = pane.diffList, !list.preparingScheduled else { return false }
        if case .commit? = pane.shownDiffList, !pane.isShownCommitListSettled { return false }
        let visible = list.stack.visibleSections.compactMap { $0.base as? EditorDiff.Key }
          .filter { !list.isCollapsed($0) }
        return visible.allSatisfy {
          guard let diff = list.diff(of: $0) else { return false }
          return diff.content == .ready && diff.isCaughtUp
        }
      }, "PR コミット差分の区画が揃う")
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
