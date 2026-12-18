import OrbeTestSupport
import QuartzCore
import SwiftUI
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// PR の概要の「状態」と未解決のスレッドの flow（fixture は `PrFixtures`。スレッドは概要のスレッド——未解決 2・解決済み 4）:
/// 初期状態（見本と同じ——修正依頼と失敗 1）→「すべて表示」→ StateHooks.swift のスレッドの「表示」（概要の一覧のまま
/// スレッドが見える位置へ送られ強調される）→ 概要の先頭へ戻って実行中のチェック → 全部成功 → チェックもレビューも無く、
/// 未解決のスレッドも無い → 結果を一度も読めずに失敗した（「取得できません」と失敗の札）。面を付けた窓の中で撮る（窓から
/// 外れるとスレッドの強調が消える）。
extension DesignFlowSnapshotTests {
  func testEditorPrStatus() throws {
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try PrFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    scene.review.showOverviewThreads()
    scene.warmUp(size: Self.statusSize)
    pumpMain(
      until: { scene.isReady && (scene.pane.diffList == nil || scene.isDiffReady) },
      "PR の中身と結果と概要の一覧が揃う")
    let failed = try PrFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { failed.cleanup() }
    failed.review.showOverviewThreads()
    failed.results.readFailure = .unreachable
    let dir = previewDir("flows")
    let steps = prStatusSteps(scene)
    try renderInPlace(
      scene.pane, name: "editor_pr_status", dir: dir, appearances: [true, false], steps: steps)
    failed.warmUp(size: Self.statusSize)
    pumpMain(
      until: { failed.isReady && (failed.pane.diffList == nil || failed.isDiffReady) },
      "結果の読みが失敗する")
    for dark in [true, false] {
      failed.pane.window?.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      RunLoop.main.run(until: Date().addingTimeInterval(0.2))
      failed.pane.layoutSubtreeIfNeeded()
      let rep = try XCTUnwrap(failed.pane.bitmapImageRepForCachingDisplay(in: failed.pane.bounds))
      failed.pane.cacheDisplay(in: failed.pane.bounds, to: rep)
      let url = dir.appendingPathComponent(
        String(
          format: "editor_pr_status_%02d_read_failure%@.png", steps.count, dark ? "" : "_light"))
      try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
      print("[flow] wrote \(url.path)")
    }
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
          scene.panel.showThread(thread)
          Self.waitForThreadRevealSettled(in: scene, path: thread.path, thread: thread.thread)
        }
      ),
      (
        "running",
        {
          scene.panel.click(.overview)
          if let stack = scene.pane.diffList?.stack as? MetalSurfaceStack,
            let first = stack.sectionIDs.first?.id
          {
            stack.scroll(toSection: first, motion: .instant)
          }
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

  /// 概要の一覧でスレッド `thread` が強調され、本文の組版となめらか送り（glide）および着地後の見えている区画の用意まで完了するのを待ち、最終フレームを反映する。
  static func waitForThreadRevealSettled(
    in scene: PrFixtures.Scene, path: String, thread: String
  ) {
    pumpMain(
      until: {
        guard let list = scene.pane.diffList,
          let stack = list.stack as? MetalSurfaceStack,
          let key = list.files.first(where: { $0.path == path }),
          !list.isCollapsed(key),
          let comments = list.diff(of: key)?.comments,
          let zone = comments.zone(thread: thread)
        else { return false }
        return zone.isHighlighted && comments.revealRequest == nil && !zone.isTypesetting
          && stack.pendingPosition == nil
          && !stack.place.scroll.isGliding(at: CACurrentMediaTime())
      }, "スレッドの組版となめらか送りが完了して強調される")
    (scene.pane.diffList?.stack as? MetalSurfaceStack)?.place.flush()
    pumpMain(
      until: {
        guard let list = scene.pane.diffList else { return false }
        return !list.preparingScheduled && scene.isDiffReady
      }, "着地位置の見えている区画の用意が揃う")
    (scene.pane.diffList?.stack as? MetalSurfaceStack)?.place.flush()
  }

  private static let statusSize = NSSize(width: 1100, height: 720)
}
