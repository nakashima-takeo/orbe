import AppKit
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testHarnessAutoFallbackFlow() throws {
    let rootWaiting = DesignSceneFixtures.harnessAutoFallbackStreamModel(.rootWaiting)
    let childWaiting = DesignSceneFixtures.harnessAutoFallbackStreamModel(.childWaiting)
    let rootStopped = DesignSceneFixtures.harnessAutoFallbackStreamModel(.rootStopped)
    var current = rootWaiting
    try flow(
      "harness_auto_fallback_flow", size: NSSize(width: 920, height: 680),
      render: { harnessFlowStage(current) }, appearances: [true, false],
      steps: [
        ("root_waiting", {}),
        ("root_waiting_expanded", { rootWaiting.toggleExpandAllLogs() }),
        ("child_waiting_from_parent", { current = childWaiting }),
        (
          "child_waiting_inspected",
          {
            childWaiting.inspectSession("s2")
            childWaiting.toggleExpandAllLogs()
          }
        ),
        ("root_stopped", { current = rootStopped }),
        ("root_stopped_expanded", { rootStopped.toggleExpandAllLogs() }),
      ])
  }
}
