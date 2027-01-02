import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testSettingsPaletteRelay() throws {
    let settings = try RelaySettings(
      pushKeys: PushKeyStore(directory: TestScratch.caseDir))
    defer { settings.stop() }
    let palette = settings.palette
    let stage = NSSize(width: 640, height: 640)
    func perform(_ action: @escaping () throws -> Void) -> () -> Void {
      {
        do { try action() } catch { XCTFail("\(error)") }
      }
    }
    try flow(
      "settings_palette_relay", size: stage,
      render: {
        paletteOverlaySnapshot(palette.render, canvas: stage)
          .environment(\.localization, palette.localization)
      },
      steps: [
        ("list", { settings.open() }),
        ("choice", { palette.render.onActivate() }),
        ("authorizing", { palette.render.onActivate() }),
        ("canceled", { palette.render.onEscape() }),
        ("authorizing_again", { palette.render.onActivate() }),
        (
          "code",
          perform {
            try RelaySettings.answerAuthorization()
            settings.wait(for: "QR コードの内容をコピー")
          }
        ),
        ("choice_with_relay", { palette.render.onEscape() }),
        ("list_with_relay", { palette.render.onEscape() }),
        ("relay_page", perform { try settings.activate("中継サーバー") }),
        ("delete_authorizing", perform { try settings.activate("削除") }),
        ("delete_canceled", { palette.render.onEscape() }),
        (
          "deleted",
          perform {
            try settings.activate("削除")
            try RelaySettings.answerAuthorization()
            settings.wait(for: "デバイスを登録")
          }
        ),
      ])
  }
}
