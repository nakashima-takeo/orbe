import OrbeTerminalWire
import XCTest

@testable import Orbe

extension TerminalTabTests {
  private static let clear = terminal(.clear, app: nil)
  private static let waysToLeave = [("シェルに戻る", Input.commandEnd), ("一覧の画面を開く", clear)]

  private func tabWithoutInput(
    after leaving: Input, from state: String = "idle", _ scene: String
  ) -> WorkspaceTab {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    play(
      scene, on: tab,
      [
        Step(input: Self.hook(state), at: 1, state: state, since: 1),
        Step(input: leaving, at: 3, state: state, since: 1),
      ])
    return tab
  }

  func testAnAgentAwayFromItsInputTakesNoInstructionUntilAnAgentIsBack() {
    for (name, leaving) in Self.waysToLeave {
      for (back, report, since) in [
        ("claude の通知", Self.terminal(.idle), 1.0),
        ("別の CLI の報告", Self.hook("idle", agent: "codex"), 1.0),
        ("別の CLI の通知", Self.terminal(.idle, app: "codex"), 4.0),
      ] {
        let scene = "\(name) → \(back)"
        let tab = tabWithoutInput(after: leaving, scene)
        XCTAssertFalse(tab.acceptsInstruction, scene)
        XCTAssertEqual(tab.terminalBody?.instructionRefusal, .leftInput, scene)
        play(scene, on: tab, [Step(input: report, at: 4, state: "idle", since: since)])
        XCTAssertTrue(tab.acceptsInstruction, scene)
      }
    }
  }

  func testWhatDoesNotShowThatTheAgentIsBackKeepsInstructionsOut() {
    for (name, leaving) in Self.waysToLeave {
      let tab = tabWithoutInput(after: leaving, from: "done", name)
      play(
        "\(name): 背景へ移した会話の報告・送り主の分からない通知・既読・リセットでは、受け付けない", on: tab,
        [
          Step(input: Self.hook("working"), at: 4, state: "working", since: 4),
          Step(input: Self.hook("done"), at: 5, state: "done", since: 5),
          Step(input: Self.clear, at: 6, state: "done", since: 5),
          Step(input: Self.terminal(.working, app: "vim"), at: 7, state: "done", since: 5),
          Step(input: .seesDone, at: 8, state: "idle", since: 5),
          Step(input: .reset, at: 9, state: "idle", since: 5),
        ])
      XCTAssertEqual(tab.terminalBody?.instructionRefusal, .leftInput, name)
    }
  }

  func testANotificationCrossingTheSuspensionOfAWaitingAgentKeepsInstructionsOut() {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    let notification = Self.hook(
      "waiting", message: AgentMessage(text: "needs permission", source: "notification"))
    play(
      "確認待ちの claude を一時停止した直後に、待ちの報告が届く", on: tab,
      [
        Step(input: Self.hook("working"), at: 1, state: "working", since: 1),
        Step(input: Self.approvalOpens, at: 2, state: "waiting", since: 2, shows: Self.approval),
        Step(input: .commandEnd, at: 3, state: "idle", since: 3),
        Step(input: notification, at: 4, state: "idle", since: 3),
      ])
    XCTAssertEqual(tab.terminalBody?.instructionRefusal, .leftInput)
  }

  func testAnAgentWhoseStateEndsWithItsCommandLeavesNoAgentToInstruct() {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    play(
      "codex がシェルに戻る", on: tab,
      [
        Step(input: Self.terminal(.idle, app: "codex"), at: 1, state: "idle", since: 1),
        Step(input: .commandEnd, at: 2, state: nil),
      ])
    XCTAssertFalse(tab.acceptsInstruction)
    XCTAssertEqual(tab.terminalBody?.instructionRefusal, .noAgent)
  }
}
