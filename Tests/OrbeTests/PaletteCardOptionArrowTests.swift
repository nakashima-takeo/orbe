import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 実 `NSWindow` 上の `PaletteCard` で、`⌥↑` / `⌥↓` の並べ替えの受け手を持つパレットは押し始めだけ並べ替えを試し、
/// 押し続けのリピートを 1 行移動へ落とさずに捨て、受け手を持たないパレットは従来どおり 1 行移動することを守る。
///
/// 壊れると何が起きるか: 優先順の面で `⌥↓` を押し続けると、候補を 1 段下げて保存した後にカーソルだけが流れ、続く
/// `⌥↓` で別の候補を並べ替えて即保存する（取り消し手段がない）。
@MainActor
final class PaletteCardOptionArrowTests: PaletteCardWindowTestCase {
  private let kDown: UInt16 = 125
  private let kUp: UInt16 = 126

  private func makeModel() -> PaletteModel {
    let model = PaletteModel()
    model.fieldVisible = false
    model.rows = (0..<4).map { PaletteModel.RowItem(label: "row\($0)") }
    model.place(1)
    model.onUp = { model.move(-1) }
    model.onDown = { model.move(1) }
    return model
  }

  func testOptionArrowRepeatIsSwallowedWhenReorderHandlerIsSet() {
    let model = makeModel()
    var reorders: [String] = []
    model.onOptionUp = {
      reorders.append("up")
      return true
    }
    model.onOptionDown = {
      reorders.append("down")
      return true
    }
    let window = mount(model)
    model.focus()
    flush(window)

    send(kDown, "\u{F701}", [.option], to: window)
    send(kDown, "\u{F701}", [.option], repeating: true, to: window)
    send(kDown, "\u{F701}", [.option], repeating: true, to: window)
    send(kUp, "\u{F700}", [.option], repeating: true, to: window)
    XCTAssertEqual(reorders, ["down"], "リピートは並べ替えを繰り返さない")
    XCTAssertEqual(model.selected, 1, "リピートを 1 行移動へ落とさない")

    model.onOptionDown = { false }
    send(kDown, "\u{F701}", [.option], to: window)
    XCTAssertEqual(model.selected, 2, "並べ替えできない行の押し始めは 1 行移動する")
    send(kDown, "\u{F701}", [.option], repeating: true, to: window)
    XCTAssertEqual(model.selected, 2, "並べ替えの受け手を持つパレットではリピートで流れない")
  }

  func testOptionArrowMovesSelectionWithoutReorderHandler() {
    let model = makeModel()
    let window = mount(model)
    model.focus()
    flush(window)

    send(kDown, "\u{F701}", [.option], to: window)
    send(kDown, "\u{F701}", [.option], repeating: true, to: window)
    XCTAssertEqual(model.selected, 3, "受け手のないパレットは押し続けも従来どおり 1 行ずつ移動する")
  }
}
