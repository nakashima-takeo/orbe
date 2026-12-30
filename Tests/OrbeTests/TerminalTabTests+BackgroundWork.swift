import OrbeTerminalWire
import XCTest

@testable import Orbe

extension TerminalTabTests {
  private static func endsLeavingWork(reply: String) -> Input {
    .hook(
      AgentHookReport(
        agent: "claude", state: "working",
        completion: AgentHookReport.Completion(message: reply)))
  }

  func testAReplyThatLeavesBackgroundWorkIsDoneOnceClaudeAwaitsNothing() {
    let reply = "開発サーバーを起動しました"
    let ends = Self.endsLeavingWork(reply: reply)
    play(
      "claude が作業の終わりを待つ間は working のままで、待つ作業が無くなると、応答文を示す done になる",
      [
        Step(input: Self.hook("working"), state: "working"),
        Step(input: ends, at: 1, state: "working"),
        Step(input: Self.terminal(.working), at: 2, state: "working"),
        Step(input: Self.terminal(.done), at: 3, state: "done", since: 3, shows: reply),
      ])
    play(
      "待っていた作業が終わって次のターンが始まると、前の応答では done にならず、次の応答で done になる",
      [
        Step(input: Self.hook("working"), state: "working"),
        Step(input: ends, at: 1, state: "working"),
        Step(input: Self.hook("working"), at: 2, state: "working"),
        Step(input: Self.terminal(.done), at: 4, state: "working"),
        Step(
          input: Self.hook("done", message: AgentMessage(text: "CI が通りました")), at: 3,
          state: "done", since: 3, shows: "CI が通りました"),
      ])
    play(
      "会話が始め直されると、前の会話の応答では done にならない",
      [
        Step(input: Self.hook("working"), state: "working"),
        Step(input: ends, at: 1, state: "working"),
        Step(input: Self.hook("idle"), at: 2, state: "idle", since: 2),
        Step(input: Self.terminal(.done), at: 3, state: "idle", since: 2),
      ])
    play(
      "サブエージェントの承認待ちの間に応答が終わっても、待ちが続く間は waiting のままで、応答文は失われない",
      [
        Step(input: Self.hook("working"), state: "working"),
        Step(input: Self.approvalOpens, at: 1, state: "waiting", since: 1, shows: Self.approval),
        Step(input: ends, at: 2, state: "waiting", since: 1, shows: Self.approval),
        Step(input: Self.terminal(.working), at: 3, state: "working", since: 3),
        Step(input: Self.approvalOpens, at: 4, state: "waiting", since: 4, shows: Self.approval),
        Step(input: Self.terminal(.done), at: 5, state: "done", since: 5, shows: reply),
      ])
    play(
      "hook の報告が遅れて読まれ、完了の通知の後に並んでも done になる",
      [
        Step(input: Self.hook("working"), state: "working"),
        Step(input: Self.terminal(.done), at: 2, state: "working"),
        Step(input: ends, at: 1, state: "done", since: 1, shows: reply),
      ])
    play(
      "完了の通知が先に届いて待ちが終わった後でも、遅れて読まれた応答の終わりの報告で done になる",
      [
        Step(input: Self.hook("working"), state: "working"),
        Step(input: Self.approvalOpens, at: 1, state: "waiting", since: 1, shows: Self.approval),
        Step(input: Self.terminal(.done), at: 3, state: "idle", since: 3),
        Step(input: ends, at: 2, state: "done", since: 2, shows: reply),
      ])
  }
}
