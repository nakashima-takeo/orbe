import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessEffortTests {
  func testRewindingReturnsToTheEffortOfThatTime() throws {
    let hub = try openConversation(launcher: launcher(["--context-positions"]))
    try select("low", in: hub)
    runTurn(in: hub)
    try select("medium", in: hub)
    runTurn(in: hub)
    try select("xhigh", in: hub)
    let stream = try showStream(of: hub)
    let last = try XCTUnwrap(HarnessRewindPoint.all(in: hub.entries(forSession: "s1")).last)

    stream.beginRewind()
    XCTAssertEqual(stream.displayedEffort, .value("medium"), "送る前から、戻した後の値を示す")
    try Support.awaitMain { try await hub.rewind(to: last.entryIndex, sending: "!say 直した") }
    Support.waitForOutcomes(in: hub, atLeast: 2)

    XCTAssertEqual(usedEfforts(in: hub), ["low", "medium"])
  }

  func testRewindingReturnsAChildToTheModelAndEffortOfThatTime() throws {
    try setDefault("xhigh", .codex)
    let hub = try openConversation(launcher: launcher(["--context-positions"]))
    Support.prioritize(hub, Support.fake(.codex))
    hub.submitHuman(try Support.toolLine("Agent", ["prompt": "!say x"]))
    waitForChildOutcomes(1, in: hub)
    let resuming = { (prompt: String) in
      try Support.toolLine("Agent", ["resume": "s2", "prompt": prompt])
    }
    hub.submitHuman(try resuming("!config-update \(Self.large)"))
    waitForChildOutcomes(2, in: hub)
    pumpMain(until: { hub.canRewind }, timeout: Support.timeout, "子の報告まで済む")
    let child = hub.sessionSnapshot(id: "s2")
    XCTAssertEqual(
      [child?.model, child?.effort], [Self.large, "medium"], "前提: 子のモデルと effort が変わった")
    let last = try XCTUnwrap(HarnessRewindPoint.all(in: hub.entries(forSession: "s1")).last)

    let line = try resuming("!say x")
    try Support.awaitMain { try await hub.rewind(to: last.entryIndex, sending: line) }
    waitForChildOutcomes(2, in: hub)

    XCTAssertEqual(hub.sessionSnapshot(id: "s2")?.model, Self.small)
    XCTAssertEqual(usedEfforts(in: hub, sessionId: "s2"), ["xhigh", "xhigh"])
  }

  func testRewindingSendsOnlyTheEffortTheUserSelected() throws {
    struct Case {
      let name: String
      var selected: String?
      var arguments: [String] = []
      let displayed: String
      let sent: [String]
    }
    let cases = [
      Case(name: "選んでいない", displayed: "medium", sent: []),
      Case(
        name: "CLI が拒否した値を選んでいる", selected: "xhigh", arguments: ["--reject-effort", "xhigh"],
        displayed: "xhigh", sent: ["xhigh", "xhigh"]),
    ]
    for item in cases {
      try setDefault(item.selected)
      let hub = try openConversation(
        launcher: launcher(["--context-positions"] + item.arguments))
      Support.prioritize(hub, Support.fake(.claude))
      let update = "!effort-update medium\n!say x"
      hub.submitHuman(update + "\n" + (try Support.toolLine("Agent", ["prompt": update])))
      waitForChildOutcomes(1, in: hub)
      pumpMain(until: { hub.canRewind }, timeout: Support.timeout, "子の報告まで済む")
      let resuming = try Support.toolLine("Agent", ["resume": "s2", "prompt": "!say x"])
      hub.submitHuman(resuming)
      waitForChildOutcomes(2, in: hub)
      pumpMain(until: { hub.canRewind }, timeout: Support.timeout, "続きの報告まで済む")
      let last = try XCTUnwrap(HarnessRewindPoint.all(in: hub.entries(forSession: "s1")).last)
      let stream = try showStream(of: hub)
      requests.clear()

      stream.beginRewind()
      XCTAssertEqual(stream.displayedEffort, .value(item.displayed), item.name)
      try Support.awaitMain { try await hub.rewind(to: last.entryIndex, sending: resuming) }
      waitForChildOutcomes(2, in: hub)

      XCTAssertEqual(sentEfforts(), item.sent, item.name)
      let saved = try runtime.conversationStore.loadConversation(id: hub.conversationId)
      XCTAssertEqual(
        saved.sessions.map(\.effort), [item.selected, item.selected], "\(item.name): 親と子の保存値")
    }
  }

  func testAnUtteranceWithoutAnEffortRecordReturnsToTheNearestKnownEffort() {
    struct Case {
      let name: String
      var before: [HarnessEntry] = []
      var after: [HarnessEntry] = []
      var currentModel = HarnessEffortTests.small
      let expected: HarnessEffortRecord?
    }
    let turn = { (model: String, effort: String) -> HarnessEntry in
      .outcome(
        .completed(
          waits: [], reportedTo: nil, held: false,
          meta: .init(kind: .claude, model: model, effort: effort, durationMs: 1)))
    }
    let cases = [
      Case(
        name: "同じモデルのターンが前後にある", before: [turn(Self.small, "low")],
        after: [turn(Self.small, "high")], expected: .desired("low")),
      Case(
        name: "同じモデルのターンが後だけにある",
        after: [turn(Self.large, "low"), turn(Self.small, "high")], expected: .desired("high")),
      Case(name: "ターンが無く、今も同じモデル", expected: .desired("medium")),
      Case(name: "ターンが無く、今は別のモデル", currentModel: Self.large, expected: nil),
    ]
    let connected = HarnessEntry.connected(
      .init(
        resumed: false, acpAgent: "fake", version: "1", agent: nil, agentSource: nil,
        systemPromptDelivery: .standard, tools: [], model: Self.small))
    let utterance = HarnessEntry.delivered(
      items: [.init(kind: .human, summary: "発話", shown: "発話")])
    for item in cases {
      let kept = [connected] + item.before
      let history = HarnessSessionHistory(
        id: "s1", seq: 1, parentId: nil, kind: .claude, model: item.currentModel,
        desiredEffort: "medium", agentIdentity: nil, canSpawnChild: true, isResumable: true,
        entries: kept + [utterance] + item.after)

      let settings = HarnessRewindSettings(rewinding: history, to: kept.count)

      XCTAssertEqual(settings.model, Self.small, item.name)
      XCTAssertEqual(settings.effort, item.expected, item.name)
    }
  }
}
