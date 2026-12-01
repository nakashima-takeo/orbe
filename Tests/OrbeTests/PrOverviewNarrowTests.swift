import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// PR の概要のページは、本体がどれほど狭くても本体の幅で組み、1 行に収まらない行は、ページの右の余白へはみ出さず、
/// 余白の手前で切れる。
///
/// 壊れると何が起きるか。頭の行・ブランチの行・説明・状態の表・未解決のスレッドのどれかが最小の幅を持つと、その区分だけが
/// ページの右の余白へはみ出し、本体の右端で切れる（状態の表とスレッドの行は、地と角丸が伸びて右の角が切れる）。
@MainActor
final class PrOverviewNarrowTests: OrbeTestCase {
  func testOverviewSectionsStayOutOfTheTrailingMarginOfANarrowBody() throws {
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try PrFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    scene.review.showOverviewThreads()
    // 窓をページより高くする（スクロールバーを右の余白に出さず、ページの下に地だけの行を残す）。
    let height: CGFloat = 4000
    scene.warmUp(size: NSSize(width: 1100, height: height))
    pumpMain(until: { scene.isReady }, "PR の中身と手元とのずれと結果が揃う")
    let panel = scene.panel
    let state = try XCTUnwrap(panel.state)
    XCTAssertFalse(try XCTUnwrap(state.results, "前提: 結果が読めている").checks.isEmpty, "前提: チェックが在る")
    XCTAssertFalse(state.placements.unresolvedThreads.isEmpty, "前提: 未解決のスレッドが在る")
    panel.isChecksOpen = true
    panel.isDescriptionOpen = true
    pumpMain(until: { panel.pullRequestDescription.blocks != nil }, "前提: 説明を段にし終える")

    let pane = scene.pane
    for width in [480, 320, 120] as [CGFloat] {
      pane.window?.setContentSize(NSSize(width: width, height: height))
      pane.layoutSubtreeIfNeeded()
      let body = pane.bodyRect
      let margin = stride(
        from: body.maxX - Theme.Layout.editorPrOverviewTrailing + 2, to: body.maxX - 1, by: 4
      ).map { $0 }
      let rows = stride(from: body.minY + 1, to: body.maxY - 2, by: 1).map { $0 }
      let intruded = { (p: PaneProbe) throws -> CGFloat? in
        for x in margin {
          let ground = try p.rgb(x, y: body.maxY - 2)
          if let y = try rows.first(where: { !PaneProbe.same(try p.rgb(x, y: $0), ground) }) {
            return y
          }
        }
        return nil
      }
      let drawn = try probe(pane) { try intruded($0) == nil }
      XCTAssertNil(try intruded(drawn), "本体の幅 \(body.width): ページの右の余白に描く行がある（y）")
    }
  }
}
