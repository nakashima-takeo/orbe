import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// PR の概要の「状態」と未解決のスレッドの flow（fixture は `PrFixtures`。スレッドは概要のスレッド——未解決 2・解決済み 4）:
/// 初期状態（見本と同じ——修正依頼と失敗 1）→「すべて表示」→ StateHooks.swift のスレッドの「表示」（差分が開き、スレッドが
/// 見える）→ 概要へ戻って実行中のチェック → 全部成功 → チェックもレビューも無く、
/// 未解決のスレッドも無い → 結果を一度も読めずに失敗した（「取得できません」と失敗の札）。
extension DesignFlowSnapshotTests {
  func testEditorPrStatus() throws {
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try PrFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    scene.review.showOverviewThreads()
    scene.warmUp(size: Self.statusSize)
    pumpMain(until: { scene.isReady }, "PR の中身と結果が揃う")
    let failed = try PrFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { failed.cleanup() }
    failed.review.showOverviewThreads()
    failed.results.readFailure = .unreachable
    var current = scene
    try flow(
      "editor_pr_status", size: Self.statusSize, render: { current.view },
      until: { current.isReady && (current.pane.diff == nil || current.isDiffReady) },
      appearances: [true, false],
      steps: prStatusSteps(scene)
        + [
          (
            "read_failure",
            {
              failed.warmUp(size: Self.statusSize)
              pumpMain(until: { failed.isReady }, "結果の読みが失敗する")
              current = failed
            }
          )
        ])
  }

  /// 同じ fixture の上で、「すべて表示」・スレッドの「表示」・結果の姿の読み直しを順に動かす手順。
  private func prStatusSteps(_ scene: PrFixtures.Scene) -> [(label: String, action: () -> Void)] {
    let reread = { (shape: PrFixtureResults.Shape, landed: @escaping (PullRequestState) -> Bool) in
      scene.results.shape = shape
      scene.panel.state?.reload()
      pumpMain(until: { scene.panel.state.map(landed) ?? false }, "読み直した結果が届く")
    }
    return [
      ("initial", {}),
      ("checks_open", { scene.panel.isChecksOpen = true }),
      (
        "show_thread",
        {
          guard
            let thread = scene.panel.state?.placements.unresolvedThreads.first(where: {
              $0.path == PrFixtureReview.path
            })
          else { return XCTFail("StateHooks.swift の未解決のスレッド") }
          scene.pane.overviewRoot().onReveal(thread)
          pumpMain(until: { scene.isDiffReady }, "スレッドの差分が開く")
        }
      ),
      (
        "running",
        {
          scene.panel.click(.overview)
          reread(.running) { $0.results?.checkCounts[.running] == 1 }
        }
      ),
      ("succeeded", { reread(.succeeded) { $0.results?.decision == .approved } }),
      (
        "quiet",
        {
          scene.review.resolveAll()
          reread(.quiet) {
            $0.results?.checks.isEmpty == true && $0.placements.unresolvedThreads.isEmpty
          }
        }
      ),
    ]
  }

  private static let statusSize = NSSize(width: 1100, height: 720)
}
