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
    var opened: WorkspaceTab?
    try receiver.assertFollows("確認待ちの会話のタブが裏で開く") {
      let wait = try XCTUnwrap(awaitJobPill().jobNotice?.wait)
      opened = wc.store.tab(forHarnessConversationId: wait.conversation)
    }
    let tab = try XCTUnwrap(opened)
    let body = try XCTUnwrap(tab.harnessBody)
    let row = { try XCTUnwrap(receiver.tab(tab.id)) }
    XCTAssertFalse(wc.visibleTab === tab)
    XCTAssertTrue(try row().heldByJob)
    XCTAssertFalse(try row().dormant)
    XCTAssertEqual(try row().agentState, "waiting")
    wc.session.select(tab)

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

    try receiver.assertFollows("実行の後に、選んでいるタブが引き継ぐ") {
      try allow(in: body)
      try awaitRun(id)
      _ = try tabHub(of: body)
    }
    XCTAssertFalse(try row().heldByJob)
  }
}
