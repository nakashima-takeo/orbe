import OrbeTerminalWire
import XCTest

@testable import Orbe

extension TerminalTabTests {
  private static let first = "1 つ目の応答"
  private static let last = "最後の応答"
  private static let failure = "ターンが失敗しました: API Error: 500"

  private static func stops(_ reply: String) -> Input {
    .hook(
      AgentHookReport(
        agent: "claude", state: "done", message: AgentMessage(text: reply, source: "tool"),
        response: reply))
  }

  private static let failsToRespond = Input.hook(
    AgentHookReport(
      agent: "claude", state: "done", message: AgentMessage(text: "API Error: 500", source: "tool"),
      hasFailed: true))
  private static let isNotResumed = Input.hook(
    AgentHookReport(agent: "claude", state: "done", hasFailed: true))
  private static let interrupted = hook("idle")
  private static let turnBegins = [
    Step(input: terminal(.working), state: nil),
    Step(input: hook("working"), state: "working"),
  ]

  private func playTurn(
    _ scene: String, _ steps: [Step], file: StaticString = #filePath, line: UInt = #line
  ) {
    play(scene, Self.turnBegins + steps, file: file, line: line)
  }

  func testATurnContinuedByAnAddedPromptIsDoneOnceWithTheLastReply() {
    playTurn(
      "claude が完了を通知するまで working のままで、最後の応答で done になる",
      [
        Step(input: Self.hook("working"), at: 1, state: "working"),
        Step(input: Self.stops(Self.first), at: 2, state: "working"),
        Step(input: Self.stops(Self.last), at: 3, state: "working"),
        Step(input: Self.terminal(.done), at: 4, state: "done", since: 4, shows: Self.last),
      ])
    play(
      "会話が始まる前に届いた作業中の通知も、その会話の最初のターンに使う",
      [
        Step(input: Self.terminal(.working), state: nil),
        Step(input: Self.hook("idle"), state: "idle"),
        Step(input: Self.hook("working"), at: 1, state: "working", since: 1),
        Step(input: Self.stops(Self.first), at: 2, state: "working", since: 1),
        Step(input: Self.terminal(.done), at: 3, state: "done", since: 3, shows: Self.first),
      ])
    playTurn(
      "作業中に会話を替えても、新しい会話の応答は、完了の通知で done になる",
      [
        Step(input: Self.hook("clear"), state: nil),
        Step(input: Self.hook("idle"), at: 1, state: "idle", since: 1),
        Step(input: Self.hook("working"), at: 2, state: "working", since: 2),
        Step(input: Self.stops(Self.first), at: 3, state: "working", since: 2),
        Step(input: Self.terminal(.done), at: 4, state: "done", since: 4, shows: Self.first),
      ])
  }

  func testAReplyIsDoneAtOnceWhileClaudeDoesNotSayItIsRunning() {
    play(
      "通知が届かないタブ",
      [
        Step(input: Self.hook("working"), state: "working"),
        Step(input: Self.stops(Self.first), at: 1, state: "done", since: 1, shows: Self.first),
        Step(input: Self.hook("working"), at: 2, state: "working", since: 2),
        Step(input: Self.interrupted, at: 3, state: "idle", since: 3),
      ])
    play(
      "始まりの hook が呼ばれない応答",
      [
        Step(input: Self.hook("idle"), state: "idle"),
        Step(input: Self.terminal(.working), at: 1, state: "idle"),
        Step(input: Self.stops(Self.first), at: 2, state: "done", since: 2, shows: Self.first),
        Step(input: Self.terminal(.done), at: 3, state: "done", since: 2, shows: Self.first),
      ])
    for (scene, lost) in [
      ("会話を背景へ移した後", Self.terminal(.clear, app: nil)), ("シェルに戻った後", .commandEnd),
    ] {
      playTurn(
        scene,
        [
          Step(input: lost, at: 1, state: "working"),
          Step(input: Self.stops(Self.first), at: 2, state: "done", since: 2, shows: Self.first),
        ])
    }
    playTurn(
      "タブをリセットした後",
      [
        Step(input: .reset, state: "idle"),
        Step(input: Self.hook("working"), at: 1, state: "working", since: 1),
        Step(input: Self.stops(Self.first), at: 2, state: "done", since: 2, shows: Self.first),
      ])
  }

  func testAReplyIsStillShownWhenTheCommandEndsBeforeClaudeSaysItIsDone() {
    playTurn(
      "応答の後、完了の通知より先にコマンドの終わりが届いても、その応答で done になる",
      [
        Step(input: Self.stops(Self.first), at: 1, state: "working"),
        Step(input: .commandEnd, at: 2, state: "working"),
        Step(input: Self.terminal(.done), at: 3, state: "done", since: 3, shows: Self.first),
      ])
  }

  func testAnInterruptedTurnIsIdleUnlessClaudeGoesOn() {
    playTurn(
      "中断すると idle になり、後から届く中断の報告でも、中断の前に送られた報告でも変わらない",
      [
        Step(input: Self.stops(Self.first), at: 1, state: "working"),
        Step(input: Self.terminal(.idle), at: 3, state: "idle", since: 3),
        Step(input: Self.hook("working"), at: 2, state: "idle", since: 3),
        Step(input: Self.interrupted, at: 4, state: "idle", since: 3),
        Step(input: Self.terminal(.working), at: 5, state: "idle", since: 3),
        Step(input: Self.hook("waiting"), at: 2, state: "idle", since: 3),
        Step(input: Self.hook("working"), at: 6, state: "working", since: 6),
        Step(input: Self.terminal(.done), at: 8, state: "working", since: 6),
        Step(input: Self.stops(Self.last), at: 7, state: "done", since: 7, shows: Self.last),
      ])
    playTurn(
      "前の終わりの通知が遅れて読まれ、その時刻より前に次のターンの報告が送られていても、次のターンは working になる",
      [
        Step(input: Self.terminal(.idle), at: 2, state: "idle", since: 2),
        Step(input: Self.terminal(.working), at: 2, state: "idle", since: 2),
        Step(input: Self.hook("working"), at: 1, state: "working", since: 1),
        Step(input: Self.stops(Self.first), at: 3, state: "working", since: 1),
        Step(input: Self.terminal(.done), at: 4, state: "done", since: 4, shows: Self.first),
      ])
    playTurn(
      "足した指示の応答が始まった後に届く中断の報告では、working のまま続く",
      [
        Step(input: Self.interrupted, at: 1, state: "working"),
        Step(input: Self.stops(Self.last), at: 2, state: "working"),
        Step(input: Self.interrupted, at: 3, state: "working"),
        Step(input: Self.terminal(.done), at: 4, state: "done", since: 4, shows: Self.last),
      ])
  }

  func testATurnThatEndsInAnAPIErrorShowsItsOwnError() {
    playTurn(
      "足した指示への応答が失敗したら、前の応答では done にせず、エラーの文で done になる",
      [
        Step(input: Self.stops(Self.first), at: 1, state: "working"),
        Step(input: Self.terminal(.error), at: 2, state: "working"),
        Step(input: Self.failsToRespond, at: 3, state: "done", since: 3, shows: Self.failure),
      ])
    playTurn(
      "失敗の報告が、失敗の通知より先に並んでも、エラーの文で done になる",
      [
        Step(input: Self.failsToRespond, at: 1, state: "working"),
        Step(input: Self.terminal(.error), at: 2, state: "done", since: 2, shows: Self.failure),
      ])
    playTurn(
      "上限に達した後に自動で再開しないと、失敗として done になる",
      [
        Step(input: Self.terminal(.error), at: 1, state: "working"),
        Step(input: Self.isNotResumed, at: 2, state: "done", since: 2, shows: "ターンが失敗しました"),
      ])
  }
}
