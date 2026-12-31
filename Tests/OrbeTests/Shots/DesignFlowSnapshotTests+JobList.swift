import SwiftUI
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testJobList() throws {
    let fixture = JobListShotFixture()
    let palette = fixture.palette(fixture.jobs, rows: fixture.attentionRows)
    let stage = NSSize(width: 640, height: 520)
    try flow(
      "job_list", size: stage,
      render: {
        paletteOverlaySnapshot(palette.render, canvas: stage)
          .environment(\.localization, LocalizationStore(language: .ja))
      },
      appearances: [true, false],
      steps: [
        ("open", {}),
        ("select_jobs", { palette.render.onJumpBottom() }),
        ("drill", { _ = palette.render.onRight() }),
        ("select_next", { palette.render.onDown() }),
        ("back", { palette.render.onEscape() }),
      ])
  }
}
