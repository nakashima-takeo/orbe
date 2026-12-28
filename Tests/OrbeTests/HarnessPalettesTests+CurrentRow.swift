import XCTest

@testable import Orbe

extension HarnessPalettesTests {
  func testSelectionOnTheCurrentModelFollowsTheModelThatReplacesIt() throws {
    for (kind, model, listsEfforts) in [
      (HarnessAgentKind.claude, "sonnet", false), (.claude, "sonnet", true),
      (.claude, "claude-haiku-4-5-20251001", false), (.codex, "gpt-6.3-astra", false),
    ] {
      let scene = try HarnessEffortScene()
      scene.state = targetState(.claude, "opus", isBlocked: true)
      let palette = scene.makePalette()
      XCTAssertEqual(palette.selectedId, "claude/option/opus")
      if listsEfforts { palette.openEfforts() }

      for isBlocked in [true, false] {
        scene.state = targetState(kind, model, isBlocked: isBlocked)
        palette.sync()
      }
      palette.closeEfforts()

      XCTAssertEqual(palette.selectedId, "\(kind.rawValue)/option/\(model)")
    }
  }

  func testSelectionTheUserMovedStaysWhenTheCurrentModelIsReplaced() throws {
    let operations: [(String, (HarnessModelPaletteModel) -> Void)] = [
      ("矢印", { $0.move(1) }),
      (
        "ポインタ",
        {
          $0.modality = .pointer
          $0.hover("claude/option/fable")
        }
      ),
      ("切替の送信", { $0.tap("claude/option/fable") }),
    ]
    for (name, operate) in operations {
      let scene = try HarnessEffortScene()
      let palette = scene.makePalette()
      operate(palette)

      scene.state = targetState(.claude, "sonnet", isBlocked: true)
      palette.sync()

      XCTAssertEqual(palette.selectedId, "claude/option/fable", name)
    }
  }

  func testConversationEffortSelectionFollowsTheValueInUseUnlessTheUserMovedIt() throws {
    let scene = try HarnessEffortScene()
    let palette = scene.makeConversationPalette()
    XCTAssertEqual(palette.selection.id, "high")

    scene.report(model: "opus", effort: "low")
    palette.sync()
    XCTAssertEqual(palette.selection.id, "low")

    palette.move(1)
    scene.report(model: "opus", effort: "max")
    palette.sync()
    XCTAssertEqual(palette.selection.id, "medium")

    scene.report(model: "sonnet", effort: "xhigh")
    palette.sync()
    XCTAssertEqual(palette.selection.id, "xhigh", "モデルが替わったら、そのモデルの値へ置き直す")
  }

  private func targetState(
    _ kind: HarnessAgentKind, _ model: String, isBlocked: Bool
  ) -> HarnessModelTargetState {
    HarnessModelTargetState(
      currentKind: kind, currentModel: model, modelSwitchBlocker: isBlocked ? .turnActive : nil,
      parentHandoffBlocker: isBlocked ? .turnActive : nil)
  }
}
