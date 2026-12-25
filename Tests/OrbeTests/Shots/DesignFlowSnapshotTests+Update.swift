import SwiftUI
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testUpdateStates() throws {
    let state = DesignSceneFixtures.updateUpToDateState()
    let settings = DesignSceneFixtures.updateSettingsModel(state)
    let size = NSSize(width: 500, height: 520)
    let l10n = LocalizationStore(language: .ja)
    try flow(
      "update_states", size: size,
      render: { paletteSnapshot(settings.render, canvas: size).environment(\.localization, l10n) },
      steps: [
        ("uptodate", {}),
        ("checking", { state.beginCheck() }),
        (
          "downloading",
          {
            state.beginDownload()
            state.setExpectedLength(13_000_000)
            state.receiveData(length: 8_300_000)
          }
        ),
        (
          "ready",
          {
            state.markReady(
              UpdateState.ReadyInfo(
                version: "0.2.0", notes: DesignSceneFixtures.updateSampleNotes, date: nil,
                size: 13_000_000))
          }
        ),
        ("failed", { state.fail(message: "接続に失敗しました") }),
      ])
  }
}
