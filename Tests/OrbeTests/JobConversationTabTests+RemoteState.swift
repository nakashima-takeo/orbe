import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobConversationTabTests {
  func testTheRemoteStateTellsWhetherAJobRunsTheConversation() throws {
    let wire = ControlWire(target: nil, jobs: runner)
    ControlServer.shared.target = wc.session
    defer { wire.teardown() }
    let receiver = try RemoteStateReceiver(sharingServerWith: wire)
    defer { receiver.close() }
    let gate = try CommandGate()
    let id = try start(steps: [
      JobRunnerTests.agent("a", "!permission first"),
      JobRunnerTests.shell("wait", gate.wait, ["dependsOn": ["a"]]),
      JobRunnerTests.agent(
        "b", "!permission second", ["continueFrom": "a", "dependsOn": ["wait"]]),
    ])
    let notice = try XCTUnwrap(awaitJobPill().jobNotice)

    try receiver.assertFollows("ジョブの会話を開く") { wc.openConversation(of: notice) }
    let tab = try XCTUnwrap(wc.visibleTab)
    let body = try XCTUnwrap(tab.harnessBody)
    let row = { try XCTUnwrap(receiver.tab(tab.id)) }
    XCTAssertTrue(try row().heldByJob)
    XCTAssertEqual(try row().agentState, "waiting")

    try receiver.assertFollows("ジョブが会話を離れる") {
      try allow(in: body)
      pumpMain(until: { body.isAwaitingJob }, timeout: 20, "ジョブの続きを待たない")
    }
    XCTAssertFalse(try row().heldByJob)
    XCTAssertFalse(try row().dormant)
    XCTAssertEqual(try row().agent, "claude")

    try receiver.assertFollows("ジョブが会話に戻る") {
      try gate.open()
      pumpMain(until: { body.isHeldByJob }, timeout: 20, "次のステップの会話につながらない")
    }
    XCTAssertTrue(try row().heldByJob)

    try receiver.assertFollows("実行の後にタブが引き継ぐ") {
      try allow(in: body)
      try awaitRun(id)
      _ = try tabHub(of: body)
    }
    XCTAssertFalse(try row().heldByJob)
  }
}
