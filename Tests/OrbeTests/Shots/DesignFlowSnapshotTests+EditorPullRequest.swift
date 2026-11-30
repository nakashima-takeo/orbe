import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// PR のパネルの flow（fixture は `PrFixtures`——本物の git の場と、PR #131 を答える差し替えの出どころ）:
/// 初期状態（本体は概要）→ 変更ファイルを開く（PR の diff）→ 確認済みを付ける → フォルダの配下をまとめて外す → リスト表示
/// → ツリーで字の絞り込み → 未確認だけ → コメントのあるだけ → 一致なし → コミットの切り替え → 「概要」の行で概要へ戻る →
/// 「説明を表示」→ 左の列を閉じる（上のバーの「概要」。一覧は `editor_pr_changed_files`）→ PR が無い（作成の入口）→ ブランチが未公開
/// → gh が認証されていない → PR の先頭が手元に無い（数えない違い）→ 既定のブランチ → コミットの題とファイル名に絵文字
/// → 変更ファイルが無い。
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
      until: { current.isReady && (current.pane.diff == nil || current.isDiffReady) },
      appearances: [true, false],
      steps: prPanelSteps(scene) + prOverviewSteps(scene) + prAnswerSteps(switchTo))
  }

  /// 左の列の手順（同じ fixture の上で、行・確認済み・リスト表示・絞り込み・切り替えを順に動かす）。
  private func prPanelSteps(_ scene: PrFixtures.Scene) -> [(label: String, action: () -> Void)] {
    let panel = scene.panel
    let pane = scene.pane
    return [
      (
        "open",
        {
          panel.click(.file("src/agent/StateHooks.swift"))
          pumpMain(
            until: { pane.showsDiff(of: "src/agent/StateHooks.swift") }, "押した行の diff")
        }
      ),
      ("viewed", { panel.toggleViewed("README.md") }),
      (
        "folder_unviewed",
        {
          panel.toggleViewed(folder: [
            "src/agent/EmitBuffer.swift", "src/agent/HookRegistry.swift",
          ])
        }
      ),
      ("list", { pane.sidebar.setPullRequestFilesAsTree(false) }),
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
          panel.show(.commits)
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
          panel.show(.files)
          panel.click(.overview)
        }
      ),
      (
        "description",
        {
          panel.isDescriptionOpen = true
          // 説明の段の列は裏で変換するので、撮る前に変換し終えるのを待つ。
          let body = panel.state?.content?.body ?? ""
          Task { await panel.pullRequestDescription.convert(body) }
          pumpMain(until: { panel.pullRequestDescription.blocks(of: body) != nil }, "説明の段の列")
        }
      ),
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
