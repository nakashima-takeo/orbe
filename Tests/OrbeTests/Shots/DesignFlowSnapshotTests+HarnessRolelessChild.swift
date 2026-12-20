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
