import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobConversationTabTests {
  func testTabsOfAnEndedRunCloseUnlessSelectedOrHoldingUnsentText() throws {
    let gate = try CommandGate()
    _ = try runner.setJob(
      JobStoreTests.define(
        "child",
        steps: ["selected", "draft", "stash", "queued", "answered"].map {
          JobRunnerTests.agent($0, "!permission x")
        }),
      in: wc.current.id, basedOn: nil)
    let id = try start(steps: [
      JobRunnerTests.subjob("s", "child"),
      JobRunnerTests.shell("wait", gate.wait, ["dependsOn": ["s"]]),
    ])
    pumpMain(until: { runner.conversationWaits.count == 5 }, timeout: 20, "確認待ちが 5 つにならない")
    let conversations = Dictionary(
      uniqueKeysWithValues: try runner.conversationsToOpen(of: id).map { ($0.step.step, $0.id) })
    let tabs = try conversations.mapValues {
      try XCTUnwrap(wc.store.tab(forHarnessConversationId: $0))
    }
    let (selected, draft) = (try XCTUnwrap(tabs["selected"]), try XCTUnwrap(tabs["draft"]))
    let composer = try XCTUnwrap(wc.harnessHost(of: draft)?.streamModel?.composer)
    composer.setComposing(true)
    composer.updateDraftFromUser("書きかけ")
    let stash = try XCTUnwrap(tabs["stash"])
    stash.harnessBody?.stash.add("次の依頼")
    let queued = try XCTUnwrap(tabs["queued"])
    let instruction = QueuedInstruction(id: UUID(), text: "予約した指示")
    try wc.session.queuedInstructions.append(
      instruction, to: XCTUnwrap(queued.queuedConversation))
    wc.session.select(selected)
    let window = try XCTUnwrap(wc.window as? OrbeWindowFake)
    window.isKey = false
    window.isScreenOpen = false

    for tab in tabs.values { try allow(in: XCTUnwrap(tab.harnessBody)) }
    pumpMain(
      until: { runner.runs[id]?.steps["wait"]?.status == .running }, timeout: 20, "呼ばれた実行が終わらない")

    let kept = conversations.filter { wc.store.containsHarnessConversation($0.value) }.keys
    XCTAssertEqual(Set(kept), ["selected", "draft", "stash", "queued"])
    XCTAssertEqual(wc.session.queuedInstructions(of: queued), [instruction])
    XCTAssertTrue(wc.activeTab === selected)
    for tab in [selected, draft, stash, queued] {
      XCTAssertEqual(try tabHub(of: XCTUnwrap(tab.harnessBody)).owner, .tab)
    }
    wc.closeTab(stash)
    XCTAssertEqual(
      wc.session.closedAgentItems(), [], "ジョブの会話は、実行の終わりに閉じても、続けてから閉じても、一覧に並べない")
    try gate.open()
    try awaitRun(id)
  }

  func testResumingAnEndedRunClosesOnlyTheTabsOfConversationsItUses() throws {
    let id = try start(steps: [
      JobRunnerTests.agent("used", "!say 1"),
      JobRunnerTests.agent("next", "!say 2", ["continueFrom": "used", "dependsOn": ["used"]]),
      JobRunnerTests.agent("unused", "!say 3"),
      JobRunnerTests.shell("failed", "false"),
    ])
    try awaitRun(id)
    let conversations = try ["used", "unused"].map {
      try XCTUnwrap(runner.conversationsToOpen(of: id, step: $0).first).id
    }
    for conversation in conversations {
      XCTAssertNotNil(
        wc.session.restoreDormantHarnessTab(
          cwd: folder, conversationId: conversation, intoWorkspaceAt: wc.activeWorkspace))
    }

    _ = try runner.forceSucceed(StepAddress(run: id, step: "failed"))

    XCTAssertEqual(try runner.store.run(id)?.status, .succeeded, "前提: どのステップも動かずに終わる")
    XCTAssertEqual(
      conversations.map(wc.store.containsHarnessConversation), [true, true],
      "強制正常で、使わなかった会話のタブが閉じた")

    _ = try runner.rerun(id, from: ["next"])
    try awaitRun(id)

    XCTAssertEqual(
      conversations.map(wc.store.containsHarnessConversation), [false, true],
      "やり直しで、使った会話のタブが残ったか、使わなかった会話のタブが閉じた")
  }

  func testTheLastTabOfAnUnsavedDocumentStaysAfterTheRun() throws {
    let repo = try TempGitRepo()
    folder = repo.root
    let id = try start(
      steps: ["a", "b"].map { JobRunnerTests.agent($0, "!permission \($0)") })
    pumpMain(until: { runner.conversationWaits.count == 2 }, timeout: 20, "確認待ちが 2 つにならない")
    let tabs = wc.current.tabs.filter { $0.harnessBody != nil }
    let document = try wc.faces(of: tabs[0].group).editor.open(repo.url("a.txt"), as: .pinned)
    document.surface.placeView.perform(#selector(NSResponder.insertText(_:)), with: "x")
    XCTAssertTrue(document.isDirty, "前提: 未保存")

    for tab in tabs { try allow(in: XCTUnwrap(tab.harnessBody)) }
    try awaitRun(id)

    let kept = wc.current.tabs.filter { $0.harnessBody != nil }
    XCTAssertEqual(kept.count, 1)
    XCTAssertTrue(
      try wc.faces(of: XCTUnwrap(kept.first).group).unsavedDocuments().contains { $0 === document })
  }
}
