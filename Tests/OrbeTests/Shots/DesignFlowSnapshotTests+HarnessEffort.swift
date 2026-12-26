import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testHarnessEffortFlow() throws {
    let scene = try HarnessEffortScene()
    let palette = scene.makePalette()
    let anchor = HarnessPopoverShotAnchor(stream: scene.stream, kind: .model)
    try flow(
      "harness_effort_flow", size: NSSize(width: 920, height: 680),
      render: {
        HarnessPopoverShotStage(stream: scene.stream, anchor: anchor) {
          HarnessModelPopoverCard(model: palette, maxHeight: $0)
        }
      },
      until: { anchor.isShown }, appearances: [true, false],
      steps: [
        ("open", {}),
        ("claude_efforts", { palette.openEfforts() }),
        ("move", { palette.move(1) }),
        ("saved", { palette.activate() }),
        ("unset", { palette.move(1) }),
        ("no_effort", { palette.move(2) }),
        ("codex", { palette.move(1) }),
        ("codex_efforts", { palette.openEfforts() }),
        ("back", { palette.escape() }),
      ])
  }
}
