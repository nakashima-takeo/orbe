import AppKit
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testHarnessAgentlessChildFlow() throws {
    for (name, size) in [
      ("harness_agentless_child_flow", NSSize(width: 920, height: 680)),
      ("harness_agentless_child_narrow", NSSize(width: 470, height: 680)),
    ] {
      let live = DesignSceneFixtures.harnessAgentlessChildStreamModel(live: true)
      let settled = DesignSceneFixtures.harnessAgentlessChildStreamModel(live: false)
      var current = live
      try flow(
        name, size: size, render: { harnessFlowStage(current) }, appearances: [true, false],
        steps: [
          ("root_live", {}),
          (
            "root_expanded",
            {
              current = settled
              DesignSceneFixtures.expandAgentlessChildDetails(settled)
              let s3Group = settled.displayedItems.workGroups.first { group in
                group.steps.contains { $0.log.main == .raw("s3") }
              }
              let s3Step = s3Group?.steps.first { $0.log.main == .raw("s3") }
              XCTAssertNotNil(s3Group, "エージェント指定のない子 s3 を含む作業グループが存在する")
              XCTAssertNotNil(s3Step, "作業グループ内にエージェント指定のない子 s3 ステップが存在する")
              if let s3Group, let s3Step {
                XCTAssertTrue(settled.isLogExpanded(s3Group.id), "s3 を含む作業グループが展開される")
                XCTAssertTrue(settled.isLogExpanded(s3Step.id), "エージェント指定のない子 s3 の起動ステップ詳細が展開される")
              }
            }
          ),
          ("deepest_child", { settled.inspectSession("s13") }),
        ])

      let sessions = DesignSceneFixtures.harnessAgentlessChildSessionsPopoverModel()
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
