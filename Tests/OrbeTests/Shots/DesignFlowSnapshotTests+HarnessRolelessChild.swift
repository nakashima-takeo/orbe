import AppKit
import XCTest

@testable import Orbe

/// 役割なしの子 `s3` の表示（ライブチップ・起動ログ・引き継ぎ境界の子リンク）と、深さ 10 の子 `s13` のパンくず
/// （標準幅と狭い窓での途中の祖先の縮約）・セッション切替パレット。
extension DesignFlowSnapshotTests {
  func testHarnessRolelessChildFlow() throws {
    for (name, size) in [
      ("harness_roleless_child_flow", NSSize(width: 920, height: 680)),
      ("harness_roleless_child_narrow", NSSize(width: 470, height: 680)),
    ] {
      let live = DesignSceneFixtures.harnessRolelessChildStreamModel(live: true)
      let settled = DesignSceneFixtures.harnessRolelessChildStreamModel(live: false)
      var current = live
      try flow(
        name, size: size, render: { harnessFlowStage(current) }, appearances: [true, false],
        steps: [
          ("root_live", {}),
          (
            "root_expanded",
            {
              current = settled
              DesignSceneFixtures.expandRolelessChildDetails(settled)
              let s3Group = settled.displayedItems.workGroups.first { group in
                group.steps.contains { $0.log.main == .raw("s3") }
              }
              let s3Step = s3Group?.steps.first { $0.log.main == .raw("s3") }
              XCTAssertNotNil(s3Group, "役割なし子 s3 を含む作業グループが存在する")
              XCTAssertNotNil(s3Step, "作業グループ内に役割なし子 s3 ステップが存在する")
              if let s3Group, let s3Step {
                XCTAssertTrue(settled.isLogExpanded(s3Group.id), "s3 を含む作業グループが展開される")
                XCTAssertTrue(settled.isLogExpanded(s3Step.id), "役割なし子 s3 の起動ステップ詳細が展開される")
              }
            }
          ),
          ("deepest_child", { settled.inspectSession("s13") }),
        ])

      let sessions = DesignSceneFixtures.harnessRolelessChildSessionsPopoverModel()
      let anchor = HarnessPopoverShotAnchor(stream: live, kind: .sessions)
      try flow(
        name + "_sessions", size: size,
        render: {
          HarnessPopoverShotStage(stream: live, anchor: anchor) {
            HarnessSessionsPopoverCard(model: sessions, maxHeight: $0)
          }
        },
        until: { anchor.isShown }, appearances: [true, false],
        steps: [("open", {})])
    }
  }
}
