import AppKit
import OrbeSound
import XCTest

@testable import Orbe

@MainActor
final class PaletteCardSegmentsTests: PaletteCardWindowTestCase {
  private func model() -> SettingsPaletteModel {
    SettingsPaletteModel(
      values: ScopedSettingsValues(global: SettingsLayer()), fontNames: [], agents: ["claude"],
      localization: LocalizationStore(language: .ja))
  }

  private func drillIntoSound(_ p: SettingsPaletteModel) throws -> NSWindow {
    let window = mount(p.render)
    p.render.selected = try XCTUnwrap(p.rootRowIndex(for: .notificationSound))
    p.render.onActivate()
    flush(window)
    XCTAssertEqual(
      p.render.segments.map(\.label), ["完了", "入力待ち"], "前提: この面がリスト直上のセグメントを立てている")
    return window
  }

  func testActivateAfterPreviewingDoesNotCrash() throws {
    let p = model()
    let window = try drillIntoSound(p)

    let startRow = p.render.selected
    send(125, "\u{F701}", to: window)
    send(125, "\u{F701}", to: window)
    flush(window)
    XCTAssertEqual(
      p.render.selected, (startRow + 2) % p.render.rows.count, "↓↓ が届いて試聴行が 2 行進んだ")

    send(36, "\r", to: window)
    flush(window)

    XCTAssertTrue(p.render.segments.isEmpty, "root ではセグメントが消える")
    XCTAssertNil(p.render.breadcrumb, "root へ戻っている")
  }
}
