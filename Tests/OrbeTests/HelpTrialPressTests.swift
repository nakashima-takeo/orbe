import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ヘルプの試し押し——一覧にある修飾キーつきの組み合わせを押すと行が光り、検索欄は変わらない。壊れると、キーを確かめただけで検索語が
/// 改行に置き換わる、選択が外れる、日本語入力の変換中に絞り込みが解けて欄と一覧が食い違う。
@MainActor
final class HelpTrialPressTests: OrbeTestCase {
  private let agents = L10nKey.helpCatAgents.rawValue

  /// 検索語を全選択した状態で ⌃O・⌥↑ を押すと、行が光り、検索語も選択も変わらない。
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

  /// 一覧に無い組み合わせは検索欄に届く（⌃A ではカーソルが行頭へ動く）。
  func testUnlistedComboReachesTheField() throws {
    let stage = try stageWithSelectedQuery()
    defer { stage.tearDown() }
    stage.press(.controlA)
    stage.release(.controlA)
    XCTAssertEqual(try stage.field().selectedRange(), NSRange(location: 0, length: 0))
    XCTAssertEqual(stage.model.query, "ハーネス")
  }

  /// 変換中は、該当行が絞り込みに隠れていても、行を光らせず絞り込みも解かない。⌘ の無い組み合わせは入力メソッドへ
  /// 渡るので、欄の文字は確かめない（テストには変換中のキーを受け取る入力メソッドが無い）。
  func testCompositionKeepsTheFilters() throws {
    for (stroke, reachesInputMethod) in [
      (HelpOverlayStage.Stroke.controlO, true), (.optionUp, true), (.commandOptionUp, false),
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

  /// ヘルプの表示中は、アプリのイベント配送（`NSApp.sendEvent`）に来た打鍵を受けて行を光らせる。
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
