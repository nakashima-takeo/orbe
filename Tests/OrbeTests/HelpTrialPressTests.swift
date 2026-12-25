import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HelpTrialPressTests: OrbeTestCase {
  private let agents = L10nKey.helpCatAgents.rawValue

  func testListedComboLightsItsRowsAndKeepsTheField() throws {
    let expected: [(HelpOverlayStage.Stroke, Set<String>)] = [
      (.controlO, ["\(agents)/⌃O"]), (.optionUp, ["\(agents)/⌥↑", "\(agents)/⌥↓"]),
    ]
    for (stroke, rows) in expected {
      let stage = try stageWithSelectedQuery()
      defer { stage.tearDown() }

      stage.press(stroke)
      XCTAssertEqual(stage.model.pressedRowIDs, rows)
      stage.release(stroke)

      XCTAssertTrue(stage.model.pressedRowIDs.isEmpty, "離せばハイライトは消える")
      XCTAssertEqual(stage.model.query, "ハーネス")
      XCTAssertEqual(try stage.field().string, "ハーネス")
      XCTAssertEqual(try stage.field().selectedRange(), NSRange(location: 0, length: 4))
    }
  }

  func testUnlistedComboReachesTheField() throws {
    let stage = try stageWithSelectedQuery()
    defer { stage.tearDown() }
    stage.press(.controlA)
    stage.release(.controlA)
    XCTAssertEqual(try stage.field().selectedRange(), NSRange(location: 0, length: 0))
    XCTAssertEqual(stage.model.query, "ハーネス")
  }

  func testCompositionKeepsTheFilters() throws {
    for (stroke, reachesInputMethod) in [
      (HelpOverlayStage.Stroke.controlO, true), (.commandOptionUp, false),
    ] {
      let stage = HelpOverlayStage()
      defer { stage.tearDown() }
      stage.model.query = "検索"
      stage.model.category = .group(.helpCatViewEdit)
      stage.model.fkey = "f"
      stage.settle()
      let field = try stage.field()
      field.setSelectedRange(NSRange(location: 2, length: 0))
      field.setMarkedText(
        "さくせい", selectedRange: NSRange(location: 4, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
      stage.settle()
      XCTAssertTrue(field.hasMarkedText(), "前提: 変換中")

      stage.press(stroke)
      XCTAssertTrue(stage.model.pressedRowIDs.isEmpty)
      stage.release(stroke)

      XCTAssertEqual(stage.model.category, .group(.helpCatViewEdit))
      XCTAssertEqual(stage.model.fkey, "f")
      if !reachesInputMethod {
        XCTAssertEqual(stage.model.query, "検索")
        XCTAssertEqual(field.string, "検索さくせい")
        XCTAssertTrue(field.hasMarkedText(), "未確定の文字が残る")
      }
    }
  }

  func testShownHelpReceivesKeysFromTheApplication() throws {
    let stage = HelpOverlayStage()
    defer { stage.tearDown() }
    NSApp.sendEvent(stage.event(.flagsChanged, .controlO))
    NSApp.sendEvent(stage.event(.keyDown, .controlO))
    stage.settle()
    XCTAssertEqual(stage.model.pressedRowIDs, ["\(agents)/⌃O"])
  }

  private func stageWithSelectedQuery() throws -> HelpOverlayStage {
    let stage = HelpOverlayStage()
    stage.model.query = "ハーネス"
    stage.settle()
    let field = try stage.field()
    XCTAssertEqual(field.string, "ハーネス", "前提: 検索語が欄に出ている")
    field.selectAll(nil)
    return stage
  }
}
