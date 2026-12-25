import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class PaletteCardQueryTests: SnapshotTestCase {
  private func mount<V: View>(_ view: V) -> NSWindow {
    let host = NSHostingView(rootView: view)
    host.frame = NSRect(x: 0, y: 0, width: 500, height: 320)
    let window = NSWindow(
      contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    holdUntilTestEnds(window)
    flush(window)
    return window
  }

  func testProgrammaticQueryClearDoesNotResetSubpaletteSelection() {
    var global = SettingsLayer()
    global[SettingKeys.fontSize] = 12
    global[SettingKeys.backgroundOpacity] = 90
    global[SettingKeys.backgroundBlur] = false
    global[SettingKeys.cursorStyleBlink] = false
    global[SettingKeys.fontFamily] = "Menlo"
    let p = SettingsPaletteModel(
      values: ScopedSettingsValues(global: global),
      fontNames: ["Menlo", "Monaco"], agents: [],
      localization: LocalizationStore(language: .ja))
    let window = mount(PaletteCard(model: p.render, maxHeight: 320))

    p.render.query = "フォント"
    p.render.onQueryChange()
    flush(window)
    XCTAssertEqual(
      p.render.rows.map(\.label),
      [
        "外観", "フォントサイズ  12pt", "フォント  Menlo", "タブタイトルのフォント  既定（システム等幅）",
        "絵文字フォント  Noto（同梱）",
      ],
      "root が見出し＋4 行へ絞られる")

    p.render.onDown()
    p.render.onActivate()
    XCTAssertEqual(p.render.selected, 1, "現在値 Menlo の行に乗る（同期直後）")

    flush(window)
    XCTAssertEqual(p.render.selected, 1, "描画更新後も現在値の行のまま（モデルの query クリアは跳ね返らない）")
    XCTAssertEqual(p.render.rows[p.render.selected].label, "● Menlo", "ハイライト＝● ＝↵ の着地点")
  }
}
