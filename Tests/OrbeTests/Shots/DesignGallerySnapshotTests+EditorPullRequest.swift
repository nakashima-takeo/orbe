import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// PR のパネルの gallery。fixture は本物の git の場と、PR #131 を答える差し替えの出どころで、本体が概要の姿（デザインの見本と
/// 同じ状態とスレッドの数。幅 1100 と、上のバーが PR の札を譲る幅 760）、左の列を閉じた姿、コミットの切り替え、
/// StateHooks.swift を選んだ姿、その PR の diff のスレッド、自分のコメント（未送信のコメントのスレッドの
/// 開いた姿と「編集」「削除」・畳んだ姿）と提案の枠のスレッド（幅 1100 と、畳んだ頭の要約が字を譲り、コメントの行の
/// 左の並びが「編集」「削除」に譲る幅 660）、PR が無いとき・表示できないとき（gh が認証されていない）・問い合わせが失敗したときの本体と
/// 左の列を dark / light で撮る。
extension DesignGallerySnapshotTests {
  func renderEditorPullRequestSnapshots(dir: URL) throws {
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let size = NSSize(width: 1100, height: 640)
    try renderEditorPullRequestPanelSnapshots(dir: dir, queriesRoot: queriesRoot)
    let own = try PrFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { own.cleanup() }
    own.review.showOwnComments()
    own.warmUp()
    pumpMain(until: { own.isReady }, "PR の中身と手元とのずれが揃う")
    own.openDiff()
    // 範囲のスレッドは畳んで、畳んだ姿も撮る（1 行のスレッドは、開いた既定の姿のまま）。スレッドは、レビューの
    // やりとりが届いてから置かれるので、絵の差し込みが出来るまで待つ。
    let range = { own.pane.diff?.comments?.zone(thread: "T_own_range") }
    pumpMain(
      until: { range() != nil && own.isDiffReady }, "PR の diff と、自分のコメントのスレッドが揃う")
    range()?.zone(.pressed(PrCommentControl.collapse))
    try writePNG(
      own.view, size: NSSize(width: 1100, height: 900), name: "editor_pr_own_comments.png",
      dir: dir, until: { own.isReady && own.isDiffReady })
    try writePNG(
      own.view, size: NSSize(width: 660, height: 900),
      name: "editor_pr_own_comments_narrow.png", dir: dir,
      until: { own.isReady && own.isDiffReady })
    let none = try PrFixtures.scene(
      .noPullRequest(published: true), queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { none.cleanup() }
    none.warmUp()
    pumpMain(until: { none.isReady }, "作成の入口の材料が揃う")
    try writePNG(
      none.view, size: size, name: "editor_pr_create.png", dir: dir, until: { none.isReady })
    for (answer, name) in [
      (PrFixtures.Answer.unavailable(.ghUnauthed), "editor_pr_unavailable.png"),
      (.failed(.unreachable), "editor_pr_failed.png"),
    ] {
      let blocked = try PrFixtures.scene(answer, queriesRoot: queriesRoot, in: TestScratch.caseDir)
      defer { blocked.cleanup() }
      blocked.warmUp()
      pumpMain(until: { blocked.isReady }, "\(name): 答えが出る")
      try writePNG(blocked.view, size: size, name: name, dir: dir, until: { blocked.isReady })
    }
  }

  /// 本体が概要の姿（概要のスレッド）・左の列を閉じた姿・コミットの切り替えと、PR の diff とそのスレッド（既定のスレッド）。
  private func renderEditorPullRequestPanelSnapshots(dir: URL, queriesRoot: URL) throws {
    let size = NSSize(width: 1100, height: 640)
    let overview = try PrFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { overview.cleanup() }
    overview.review.showOverviewThreads()
    overview.warmUp()
    pumpMain(until: { overview.isReady }, "PR の中身と手元とのずれと結果が揃う")
    try writePNG(
      overview.view, size: size, name: "editor_pr.png", dir: dir,
      until: { overview.isReady && overview.isDiffReady })
    try writePNG(
      overview.view, size: NSSize(width: 760, height: 480), name: "editor_pr_narrow.png",
      dir: dir, until: { overview.isReady && overview.isDiffReady })
    overview.pane.toggleSidebar()
    try writePNG(
      overview.view, size: size, name: "editor_pr_focus.png", dir: dir,
      until: { overview.isReady && overview.isDiffReady })
    overview.pane.toggleSidebar()
    overview.pane.selectPullRequestTab(.commits)
    try writePNG(
      overview.view, size: size, name: "editor_pr_commits.png", dir: dir,
      until: { overview.isReady && overview.isDiffReady })
    let scene = try PrFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    scene.warmUp()
    pumpMain(until: { scene.isReady }, "PR の中身と手元とのずれが揃う")
    scene.panel.click(.file("src/agent/StateHooks.swift"))
    try writePNG(
      scene.view, size: size, name: "editor_pr_diff.png", dir: dir,
      until: { scene.isReady && scene.pane.showsDiff(of: "src/agent/StateHooks.swift") })
    scene.openDiff()
    pumpMain(until: { scene.isDiffReady }, "PR の diff とスレッドが揃う")
    try writePNG(
      scene.view, size: NSSize(width: 1100, height: 760), name: "editor_pr_comments.png", dir: dir,
      until: { scene.isReady && scene.isDiffReady })
  }
}
