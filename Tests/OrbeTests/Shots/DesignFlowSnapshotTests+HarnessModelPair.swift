import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testHarnessModelPairFlow() throws {
    for (name, size) in [
      ("harness_model_pair_flow", NSSize(width: 920, height: 680)),
      ("harness_model_pair_narrow", NSSize(width: 470, height: 680)),
    ] {
      let rich = DesignSceneFixtures.harnessRichStreamModel()
      let handoff = DesignSceneFixtures.harnessHandoffStreamModel(expanded: true)
      let effort = DesignSceneFixtures.harnessEffortStreamModel()
      var current = rich
      try flow(
        name, size: size, render: { modelPairStage(current) }, appearances: [true, false],
        steps: [
          ("root", {}),
          ("grandchild", { rich.inspectSession("s6") }),
          ("handoff", { current = handoff }),
          ("effort", { current = effort }),
          ("effort_child", { effort.inspectSession("s2") }),
        ])

      let sessions = DesignSceneFixtures.harnessSessionsPopoverModel(
        activeSessionId: "s6", includeDuplicateAndUnsetModel: true)
      let anchor = HarnessPopoverShotAnchor(stream: rich, kind: .sessions)
      try flow(
        name + "_sessions", size: size,
        render: {
          HarnessPopoverShotStage(stream: rich, anchor: anchor) {
            HarnessSessionsPopoverCard(model: sessions, maxHeight: $0)
          }
        },
        until: { anchor.isShown }, appearances: [true, false],
        steps: [("open", {})])
    }
  }

  private func modelPairStage(_ model: HarnessStreamModel) -> some View {
    HarnessTabScreenView(model: model)
      .environment(\.chromeTranslucency, ChromeTranslucency())
      .environment(\.localization, LocalizationStore(language: .ja))
      .environment(\.chromeFontResolver, ChromeFontResolver())
  }
}
