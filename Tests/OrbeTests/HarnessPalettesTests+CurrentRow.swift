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

  func testConversationEffortSelectionIsKeptWhileTheChangeIsBlocked() throws {
    for blockedBy in [HarnessEffortChangeBlocker.effortChanging, .approvalPolicySwitching] {
      for (steps, expected) in [(0, "low"), (1, "xhigh")] {
        let scene = try HarnessEffortScene()
        var blocker: HarnessEffortChangeBlocker?
        var applied: [String] = []
        let palette = scene.makeConversationPalette(
          blocker: blocker,
          applyEffort: .sync {
            applied.append($0)
            return .changed
          })
        for _ in 0..<steps { palette.move(1) }

        blocker = blockedBy
        scene.report(model: "opus", effort: "low")
        palette.sync()
        palette.move(1)
        palette.activate()
        XCTAssertEqual(applied, [], "止まっている間は操作を受け付けない")

        blocker = nil
        palette.sync()
        palette.activate()
        XCTAssertEqual(applied, [expected], "\(blockedBy)・移動 \(steps) 回")
      }
    }
  }

  func testConversationEffortSelectionReturnsToTheValueInUseWhenTheRowNoLongerApplies() throws {
    let removeCandidate: (HarnessEffortScene) -> Void = {
      let remaining = HarnessEffortScene.claudeEfforts.filter { $0.value != "max" }
      $0.catalog.recordFetched(
        ["opus": HarnessEffortCandidates(options: remaining, recommended: "medium")], for: .claude,
        startedAt: .now)
    }
    let replaceModel: (HarnessEffortScene) -> Void = {
      $0.report(model: "sonnet", effort: "medium")
    }
    for (name, expected, change) in [
      ("候補から無くなった", "high", removeCandidate), ("モデルが替わった", "medium", replaceModel),
    ] {
      for blockedBy in [nil, HarnessEffortChangeBlocker.modelSwitching] {
        let scene = try HarnessEffortScene()
        var blocker: HarnessEffortChangeBlocker?
        let palette = scene.makeConversationPalette(blocker: blocker)
        palette.jump(1)
        XCTAssertEqual(palette.selection.id, "max")

        blocker = blockedBy
        change(scene)
        palette.sync()
        blocker = nil
        palette.sync()

        XCTAssertEqual(palette.selection.id, expected, "\(name)・\(String(describing: blockedBy))")
      }
    }
  }

  private func targetState(
    _ kind: HarnessAgentKind, _ model: String, isBlocked: Bool
  ) -> HarnessModelTargetState {
    HarnessModelTargetState(
      currentKind: kind, currentModel: model, modelSwitchBlocker: isBlocked ? .turnActive : nil,
      parentHandoffBlocker: isBlocked ? .turnActive : nil)
  }
}
