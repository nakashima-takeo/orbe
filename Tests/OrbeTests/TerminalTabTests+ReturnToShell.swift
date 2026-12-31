import OrbeTerminalWire
import XCTest

@testable import Orbe

extension TerminalTabTests {
  private func tabReturnedToShell(from state: String = "idle", at end: TimeInterval) -> WorkspaceTab
  {
    let tab = WorkspaceTab.alone(cwd: "/tmp")
    play(
      "claude がシェルに戻る", on: tab,
      [
        Step(input: Self.hook(state), at: 1, state: state, since: 1),
        Step(input: .commandEnd, at: end, state: state, since: 1),
      ])
    return tab
  }

  func testAnAgentThatReturnedToTheShellTakesNoInstructionUntilItReportsAgain() {
    let returning: [(String, Input)] = [
      ("hook の報告", Self.hook("idle")), ("端末への通知", Self.terminal(.idle)),
      ("別の CLI の報告", Self.hook("idle", agent: "codex")),
      ("別の CLI の通知", Self.terminal(.idle, app: "codex")),
    ]
    for (name, report) in returning {
      let tab = tabReturnedToShell(at: 3)
      XCTAssertFalse(tab.acceptsInstruction, name)
      XCTAssertEqual(tab.terminalBody?.instructionRefusal, .returnedToShell, name)
      play(
        name, on: tab,
        [Step(input: report, at: 4, state: "idle", since: name == "別の CLI の通知" ? 4 : 1)])
      XCTAssertTrue(tab.acceptsInstruction, name)
    }
  }

  func testWhatDoesNotShowThatTheAgentIsBackKeepsInstructionsOut() {
    let tab = tabReturnedToShell(from: "done", at: 3)
    play(
      "戻る前に送られた報告・送り主の分からない通知・既読・リセットでは、受け付けない", on: tab,
      [
        Step(input: Self.hook("done"), at: 2, state: "done", since: 1),
        Step(input: Self.terminal(.clear, app: nil), at: 4, state: "done", since: 1),
        Step(input: Self.terminal(.working, app: "vim"), at: 5, state: "done", since: 1),
        Step(input: .seesDone, at: 6, state: "idle", since: 1),
        Step(input: .reset, at: 7, state: "idle", since: 1),
      ])
    XCTAssertEqual(tab.terminalBody?.instructionRefusal, .returnedToShell)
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
    XCTAssertEqual(tab.terminalBody?.instructionRefusal, .returnedToShell)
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
