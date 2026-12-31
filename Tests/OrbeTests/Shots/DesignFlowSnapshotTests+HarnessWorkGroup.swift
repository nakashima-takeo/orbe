import AppKit
import SwiftUI
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testHarnessWorkGroupFlow() throws {
    let model = DesignSceneFixtures.harnessWorkGroupModel()
    let groups = model.displayedItems.workGroups
    let firstGroup = try XCTUnwrap(groups.first)
    let delegatedGroup = try XCTUnwrap(groups.first { !$0.delegatedAgents.isEmpty })
    let editStepId = try XCTUnwrap(firstGroup.steps.first { $0.category == .edit }?.id)
    let latestGroupId = try XCTUnwrap(groups.last?.id)
    try flow(
      "harness_work_group_flow", size: NSSize(width: 920, height: 900),
      render: {
        HarnessTabScreenView(model: model)
          .environment(\.chromeTranslucency, ChromeTranslucency())
          .environment(\.localization, LocalizationStore(language: .ja))
          .environment(\.chromeFontResolver, ChromeFontResolver())
      },
      appearances: [true, false],
      steps: [
        ("folded", {}),
        ("group_open", { model.toggleLogExpanded(delegatedGroup.id) }),
        (
          "step_diff_open",
          {
            model.toggleLogExpanded(firstGroup.id)
            model.toggleLogExpanded(editStepId)
          }
        ),
        ("expand_all", { model.toggleExpandAllLogs() }),
        ("collapse_all", { model.toggleExpandAllLogs() }),
        (
          "running_advanced",
          {
            model.toggleLogExpanded(latestGroupId)
            DesignSceneFixtures.advanceHarnessWorkGroupRunningTurn(model)
          }
        ),
      ])
  }
}
