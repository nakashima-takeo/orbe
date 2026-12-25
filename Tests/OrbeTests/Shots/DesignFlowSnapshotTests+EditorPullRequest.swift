import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// PR のパネルの flow（fixture は `PrFixtures`——本物の git の場と、PR #131 を答える差し替えの出どころ）:
/// 初期状態（本体は概要の一覧）→ 変更ファイルを開く（PR の個別の diff）→ 選んでいないファイルの行のメニュー（行に枠）→
/// 確認済みを付ける → フォルダの配下をまとめて外す → リスト表示 → ツリーで字の絞り込み → 未確認だけ → コメントのあるだけ →
/// 一致なし → コミットの切り替え → 「概要」の行で概要の一覧へ戻る → 「説明を表示」→ 左の列を閉じる（上のバーの「概要（すべての
/// 変更）」。一覧は `editor_pr_changed_files`）→ PR が無い（作成の入口）→ ブランチが未公開 → gh が認証されていない → PR の先頭が
/// 手元に無い（数えない違い）→ 既定のブランチ → コミットの題とファイル名に絵文字 → 変更ファイルが無い。
extension DesignFlowSnapshotTests {
  func testEditorPr() throws {
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try PrFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    scene.warmUp()
    pumpMain(until: { scene.isReady }, "PR の中身と手元とのずれが揃う")
    var current = scene
    var others: [PrFixtures.Scene] = []
    defer { others.forEach { $0.cleanup() } }
    let switchTo = { (answer: PrFixtures.Answer) in
      guard
        let next = try? PrFixtures.scene(answer, queriesRoot: queriesRoot, in: TestScratch.caseDir)
      else { return XCTFail("fixture") }
      next.warmUp()
      pumpMain(until: { next.isReady }, "答えが出る")
      others.append(next)
      current = next
    }
    try flow(
      "editor_pr", size: NSSize(width: 1100, height: 640), render: { current.view },
      until: {
        current.isReady && (current.pane.diffList == nil || current.isDiffReady)
          && (!current.panel.isDescriptionOpen
            || (current.pane.diffList?.lead as? PrOverviewZone)?.isDescriptionSettled == true)
      },
      appearances: [true, false],
      steps: prPanelSteps(scene) + prFilterSteps(scene) + prOverviewSteps(scene)
        + prAnswerSteps(switchTo))
  }

  /// 左の列の手順（同じ fixture の上で、行・行のメニュー・確認済み・リスト表示を順に動かす）。
  private func prPanelSteps(_ scene: PrFixtures.Scene) -> [(label: String, action: () -> Void)] {
    let panel = scene.panel
    let pane = scene.pane
    var closeMenu: () -> Void = {}
    return [
      (
        "open",
        {
          panel.click(.file("src/agent/StateHooks.swift"))
          pumpMain(
            until: { pane.showsDiff(of: "src/agent/StateHooks.swift") }, "押した行の diff")
        }
      ),
      (
        "menu",
        {
          guard let row = panel.layout.index[.file("README.md")] else {
            return XCTFail("README.md の行が無い")
          }
          closeMenu = self.openMenu(pane.pullRequestList.list, row: row)
        }
      ),
      (
        "viewed",
        {
          closeMenu()
          panel.toggleViewed("README.md")
        }
      ),
      (
        "folder_unviewed",
        {
          panel.toggleViewed(folder: [
            "src/agent/EmitBuffer.swift", "src/agent/HookRegistry.swift",
          ])
        }
      ),
      ("list", { pane.sidebar.setPullRequestFilesAsTree(false) }),
    ]
  }

  /// 左の列の絞り込みと切り替えの手順。
  private func prFilterSteps(_ scene: PrFixtures.Scene) -> [(label: String, action: () -> Void)] {
    let panel = scene.panel
    let pane = scene.pane
    return [
      (
        "filtered",
        {
          pane.sidebar.setPullRequestFilesAsTree(true)
          panel.setFilterText("hook")
        }
      ),
      (
        "unviewed_only",
        {
          panel.setFilterText("")
          panel.toggleUnviewedOnly()
        }
      ),
      (
        "commented_only",
        {
          panel.toggleUnviewedOnly()
          panel.toggleCommentedOnly()
        }
      ),
      (
        "no_match",
        {
          panel.toggleCommentedOnly()
          panel.setFilterText("zzz")
        }
      ),
      (
        "commits",
        {
          panel.setFilterText("")
          pane.selectPullRequestTab(.commits)
        }
      ),
    ]
  }

  /// 概要へ戻る・説明を開く・左の列を閉じて上のバーの「概要」を出す手順。
  private func prOverviewSteps(_ scene: PrFixtures.Scene) -> [(label: String, action: () -> Void)] {
    let panel = scene.panel
    let pane = scene.pane
    return [
      (
        "overview",
        {
          pane.selectPullRequestTab(.files)
          panel.click(.overview)
        }
      ),
      ("description", { panel.isDescriptionOpen = true }),
      ("focus", { pane.toggleSidebar() }),
    ]
  }

  /// worktree の今の PR の答えごとの手順（答え方の違う fixture へ移る）。
  private func prAnswerSteps(_ switchTo: @escaping (PrFixtures.Answer) -> Void) -> [(
    label: String, action: () -> Void
  )] {
    [
      ("no_pull_request", { switchTo(.noPullRequest(published: true)) }),
      ("unpublished", { switchTo(.noPullRequest(published: false)) }),
      ("gh_unauthed", { switchTo(.unavailable(.ghUnauthed)) }),
      ("not_fetched", { switchTo(.notFetched) }),
      ("default_branch", { switchTo(.defaultBranch) }),
      ("emoji", { switchTo(.emoji) }),
      ("no_files", { switchTo(.noFiles) }),
    ]
  }
}
