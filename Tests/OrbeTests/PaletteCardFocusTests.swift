import AppKit
import XCTest

@testable import Orbe

@MainActor
final class PaletteCardFocusTests: PaletteCardWindowTestCase {
  private func setMode(
    _ model: PaletteModel, fieldVisible: Bool, breadcrumb: String?, rows: Int,
    in window: NSWindow? = nil
  ) {
    model.selected = 0
    model.query = ""
    model.fieldVisible = fieldVisible
    model.fieldIsFilter = fieldVisible
    model.breadcrumb = breadcrumb
    model.rows = (0..<rows).map { .init(label: "row\($0)") }
    model.focus()
    if let window { flush(window) }
  }

  func testKeyIntentsSurviveDrillInAndBack() {
    var log: [String] = []
    let model = PaletteModel()
    model.onDown = { log.append("down") }
    model.onActivate = { log.append("activate") }
    model.onRight = {
      log.append("right")
      return true
    }
    setMode(model, fieldVisible: true, breadcrumb: nil, rows: 5)
    let window = mount(model)
    model.focus()
    flush(window)

    log = []
    send(125, "\u{F701}", to: window)
    send(124, "\u{F703}", to: window)
    send(36, "\r", to: window)
    XCTAssertEqual(log, ["down", "right", "activate"], "前提: 入力欄ありモードで 3 キーとも届く")

    setMode(model, fieldVisible: false, breadcrumb: "‹ parent", rows: 3, in: window)
    log = []
    send(125, "\u{F701}", to: window)
    send(124, "\u{F703}", to: window)
    send(36, "\r", to: window)
    XCTAssertEqual(log, ["down", "right", "activate"], "入力欄なしモードでは器が 3 キーとも捕捉する")

    setMode(model, fieldVisible: true, breadcrumb: nil, rows: 5, in: window)
    log = []
    send(125, "\u{F701}", to: window)
    send(124, "\u{F703}", to: window)
    send(36, "\r", to: window)
    XCTAssertEqual(
      log, ["down", "right", "activate"],
      "復帰後も ↵（決定）と →（ドリルイン）が届く＝入力欄が新規 mount されず focus を取りこぼさない")
  }
}
