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
    XCTAssertEqual(try row().acceptsInstruction, false)
    wc.session.select(tab)

    try receiver.assertFollows("ジョブが会話を離れる") {
      try allow(in: body)
      pumpMain(until: { body.isAwaitingJob }, timeout: 20, "ジョブの続きを待たない")
    }
    XCTAssertFalse(try row().heldByJob)
    XCTAssertFalse(try row().dormant)
    XCTAssertEqual(try row().agent, "claude")
    XCTAssertEqual(try row().acceptsInstruction, false)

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
    XCTAssertEqual(try row().acceptsInstruction, true)
  }

  func testATabNotYetWokenIsNotDormantWhileARunUsesItsConversation() throws {
    let wire = ControlWire(target: nil, jobs: runner)
    ControlServer.shared.target = wc.session
    defer { wire.teardown() }
    let receiver = try RemoteStateReceiver(sharingServerWith: wire)
    defer { receiver.close() }
    let gate = try CommandGate()
    let id = try start(steps: [
      JobRunnerTests.agent("a", "!say 1"),
      JobRunnerTests.shell("wait", gate.wait, ["dependsOn": ["a"]]),
    ])
    pumpMain(
      until: { runner.runs[id]?.steps["wait"]?.status == .running }, timeout: 20, "次のステップが始まらない")
    let conversation = try XCTUnwrap(runner.conversationsToOpen(of: id).first).id
    wc.harnessConversationStore.scheduleComposerDraftSave(
      "実行の後もタブを残す", scope: .conversation(conversation))

    var opened: WorkspaceTab?
    try receiver.assertFollows("実行が使っている会話のタブを足す") {
      opened =
        wc.session.restoreDormantHarnessTab(
          cwd: folder, conversationId: conversation, intoWorkspaceAt: wc.activeWorkspace)?.tab
    }
    let tab = try XCTUnwrap(opened)
    XCTAssertEqual(receiver.tab(tab.id)?.dormant, false)
    XCTAssertEqual(receiver.tab(tab.id)?.heldByJob, false)
    XCTAssertEqual(receiver.tab(tab.id)?.acceptsInstruction, false)

    try receiver.assertFollows("実行が終わる") {
      try runner.cancel(id)
      try awaitRun(id)
    }
    XCTAssertEqual(receiver.tab(tab.id)?.dormant, true)
    XCTAssertEqual(receiver.tab(tab.id)?.acceptsInstruction, true)

    try receiver.assertFollows("実行をやり直す") { _ = try runner.rerun(id, from: ["wait"]) }
    XCTAssertEqual(receiver.tab(tab.id)?.dormant, false)
    XCTAssertEqual(receiver.tab(tab.id)?.acceptsInstruction, false)

    try gate.open()
    try awaitRun(id)
  }
}
