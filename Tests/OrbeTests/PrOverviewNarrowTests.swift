import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// PR の概要の区分（頭の行・ブランチの行・「状態」・未解決のスレッド）は、本体がどれほど狭くても、本体の幅より広くならない
/// ——1 行に収まらない行は、行の右端で切れる。
///
/// 壊れると何が起きるか。区分の 1 つでも最小の幅を持つと、ページがその幅まで広がり、概要の host がはみ出した中身を中央に
/// 置いて、左の列の上と本体の外へ描く（狭い窓で概要が左の列に重なり、題や表が右端で切れる）。
@MainActor
final class PrOverviewNarrowTests: OrbeTestCase {
  func testOverviewSectionsNeverGrowWiderThanANarrowBody() throws {
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try PrFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    scene.review.showOverviewThreads()
    scene.warmUp()
    pumpMain(until: { scene.isReady }, "PR の中身と手元とのずれと結果が揃う")
    let panel = scene.panel
    let state = try XCTUnwrap(panel.state)
    let content = try XCTUnwrap(state.content)
    panel.isChecksOpen = true
    let sections: [(name: String, view: AnyView)] = [
      ("頭の行", AnyView(PrOverviewMeta(content: content))),
      ("ブランチの行", AnyView(PrOverviewBranches(panel: panel, content: content))),
      ("状態", AnyView(PrOverviewStatus(panel: panel, state: state))),
      ("未解決のスレッド", AnyView(PrOverviewThreads(panel: panel, state: state, onReveal: { _ in }))),
    ]
    for width in [320, 200, 120, 40] as [CGFloat] {
      for section in sections {
        let host = NSHostingController(
          rootView: section.view.environment(\.localization, LocalizationStore(language: .ja)))
        let size = host.sizeThatFits(in: CGSize(width: width, height: 10_000))
        XCTAssertLessThanOrEqual(size.width, width, "幅 \(width): \(section.name)が本体の幅を越える")
      }
    }
  }
}
