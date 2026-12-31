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
}
