import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessTabRestoreTests {
  private struct DummyResumeError: LocalizedError {
    var errorDescription: String? { "resume boom" }
  }

  func testSelectingDormantHarnessRebindsSyncsCwdGroupAndAllowsForeignWorkspaceId() throws {
    let cachedDir = try makeDir("cached-wt")
    let canonicalDir = try makeDir("canonical-wt")
    let convId = UUID()
    let foreignWsId = UUID()
    let currentWsId = UUID()

    do {
      let store = HarnessConversationStore.open(pruneOnOpen: false)
      defer { store.close() }
      seedConversation(
        in: store, id: convId, cwd: canonicalDir, workspaceId: foreignWsId,
        workspaceRootPath: canonicalDir, title: "設計メモ")
    }

    try writeWorkspaces(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0,
        workspaces: [
          WorkspaceState(
            name: "main", rootPath: cachedDir, activeTab: 0,
            tabs: [
              .terminal(cwd: cachedDir),
              .harness(cwd: cachedDir, conversationId: convId),
              .terminal(cwd: canonicalDir),
            ],
            id: currentWsId)
        ]))

    let wc = WindowController(window: OrbeWindowFake())
    defer { wc.session.finalizeHarnessForTermination() }

    try Support.trust(canonicalDir, in: wc.harnessConfigStore)

    var scheduledSave = false
    wc.session.saveDelay.schedule = { _, _ in scheduledSave = true }

    let harnessTab = wc.current.tabs[1]
    let canonicalTerminal = wc.current.tabs[2]
    XCTAssertNotEqual(harnessTab.groupKey, canonicalTerminal.groupKey, "前提: 再結合前は別連")

    let w = ControlWire(target: nil)
    wire = w
    w.send([
      "jsonrpc": "2.0", "id": 1, "method": "wait_for_event",
      "params": ["kinds": ["title"], "tabId": harnessTab.id],
    ])
    w.barrier()

    wc.session.select(.tab(harnessTab))

    guard case .saved(let saved, let failure) = harnessTab.harnessBody?.binding else {
      return XCTFail("選択後は .saved に再結合される")
    }
    XCTAssertNil(failure)
    XCTAssertEqual(saved.workspaceId, foreignWsId, "DB の workspace_id を書き換えず許容する")
    XCTAssertEqual(harnessTab.cwd, canonicalDir, "DB 正本 cwd へ更新される")
    XCTAssertTrue(harnessTab.group === canonicalTerminal.group, "正本 cwd の既存連へ移る")
    XCTAssertEqual(harnessTab.harnessBody?.conversationTitle, "設計メモ")
    XCTAssertTrue(scheduledSave, "cwd 乖離収束で保存予約される")

    let response = try XCTUnwrap(w.nextResponse())
    let event = try XCTUnwrap((response["result"] as? [String: Any])?["event"] as? [String: Any])
    XCTAssertEqual(event["value"] as? String, "設計メモ", "初回再結合で title イベントが流れる")

    let persisted = try wc.harnessConversationStore.loadConversation(id: convId.uuidString)
    XCTAssertEqual(persisted.workspaceId, foreignWsId, "DB 上の workspace_id も不変")

    harnessTab.harnessBody?.syncConversationTitle("更新後")
    wc.session.select(0)
    wc.session.select(.tab(harnessTab))
    XCTAssertEqual(harnessTab.harnessBody?.conversationTitle, "更新後")
  }

  func testHarnessTitleEventsAndListTabsFollowTheDisplayedTitle() throws {
    let cachedDir = try makeDir("cached")
    let canonicalDir = try makeDir("canonical")
    let convId = UUID()
    do {
      let store = HarnessConversationStore.open(pruneOnOpen: false)
      defer { store.close() }
      seedConversation(in: store, id: convId, cwd: canonicalDir, title: "")
    }
    try writeSingleWorkspace(
      dir: TestScratch.caseDir.path,
      tabs: [.terminal(cwd: cachedDir), .harness(cwd: cachedDir, conversationId: convId)])
    let session = SessionController()
    session.start()
    defer { session.finalizeHarnessForTermination() }
    let tab = session.current.tabs[1]
    let body = try XCTUnwrap(tab.harnessBody)
    let root = session.current.rootPath

    let w = ControlWire(target: nil)
    wire = w
    func assertTitleEvent(
      id: Int, _ expected: String, _ why: String, line: UInt = #line, by change: () -> Void
    ) throws {
      w.send([
        "jsonrpc": "2.0", "id": id, "method": "wait_for_event",
        "params": ["kinds": ["title"], "tabId": tab.id],
      ])
      w.barrier()
      change()
      let event = (w.nextResponse()?["result"] as? [String: Any])?["event"] as? [String: Any]
      XCTAssertEqual(event?["value"] as? String, expected, why, line: line)
      let row = try session.controlListTabs(workspaceId: nil).get()
        .first { ($0["tabId"] as? Int) == tab.id }
      XCTAssertEqual(row?["title"] as? String, expected, why, line: line)
    }

    let derived = TabTitle.derive(pwd: canonicalDir, root: root)
    XCTAssertNotEqual(tab.displayTitle(workspaceRoot: root), derived, "前提: 保存時の cwd の派生名")
    try assertTitleEvent(id: 1, derived, "会話名が無い会話は cwd の収束が表示名を変える") {
      session.select(.tab(tab))
    }
    try assertTitleEvent(id: 2, "設計メモ", "会話名が cwd 派生名より優先") {
      body.syncConversationTitle("設計メモ")
    }
    try assertTitleEvent(id: 3, "固定名", "explicitTitle が会話名より優先") {
      tab.explicitTitle = "固定名"
    }
    try assertTitleEvent(id: 4, "更新後", "explicitTitle の下での会話名の変化はイベントにならない") {
      body.syncConversationTitle("更新後")
      w.barrier()
      tab.explicitTitle = nil
    }
  }

  func testRebindingIntoAnExistingGroupReleasesTheOldFaces() throws {
    let cachedDir = try makeDir("cached-wt")
    let canonicalDir = try makeDir("canonical-wt")
    let convId = UUID()
    do {
      let store = HarnessConversationStore.open(pruneOnOpen: false)
      defer { store.close() }
      seedConversation(in: store, id: convId, cwd: canonicalDir)
    }
    try writeSingleWorkspace(
      dir: cachedDir,
      tabs: [.terminal(cwd: canonicalDir), .harness(cwd: cachedDir, conversationId: convId)])
    let wc = WindowController(window: OrbeWindowFake())
    defer { wc.session.finalizeHarnessForTermination() }
    try Support.trust(canonicalDir, in: wc.harnessConfigStore)
    let (terminalTab, harnessTab) = (wc.current.tabs[0], wc.current.tabs[1])
    weak var gone = wc.faces(of: harnessTab.group)
    weak var kept = wc.faces(of: terminalTab.group)
    XCTAssertNotNil(gone, "前提: 面がある")

    wc.session.select(.tab(harnessTab))

    XCTAssertTrue(harnessTab.group === terminalTab.group, "前提: 正本 cwd の連に統合")
    pumpMain(until: { gone == nil }, "無くなった連の面は解放される")
    XCTAssertNotNil(kept, "行き先の連の面は残る")
  }

  func writeSingleWorkspace(dir: String, tabs: [TabState]) throws {
    try writeWorkspaces(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0,
        workspaces: [WorkspaceState(name: "main", rootPath: dir, activeTab: 0, tabs: tabs)]))
  }

  func testSelectingDormantHarnessMapsMissingCorruptAndDatabaseUnavailable() throws {
    let dir = try makeDir("errors")
    let (missingId, corruptId, lockedId) = (UUID(), UUID(), UUID())
    let corruptState = TabState.harness(
      cwd: dir, conversationId: corruptId, explicitTitle: "keep-me", id: TestTabIds.next())
    do {
      let store = HarnessConversationStore.open(pruneOnOpen: false)
      defer { store.close() }
      seedConversation(in: store, id: corruptId, cwd: dir, title: "壊れ会話")
      store.saveStash([.init(seq: 2, text: "stash")], scope: .conversation(missingId))
      store.scheduleComposerDraftSave("/model", scope: .conversation(missingId))
    }
    let dbURL = try harnessConversationsFolder().appendingPathComponent("db.sqlite")
    try SQLiteDatabase(url: dbURL).run(
      "UPDATE entries SET payload_json = '{\"type\":\"unknown\"}' WHERE conversation_id = ?",
      [.text(corruptId.uuidString)])

    try writeSingleWorkspace(
      dir: dir,
      tabs: [
        .terminal(cwd: dir),
        .harness(cwd: dir, conversationId: missingId),
        corruptState,
      ])

    do {
      let wc = WindowController(window: OrbeWindowFake())
      defer { wc.session.finalizeHarnessForTermination() }

      wc.session.select(1)
      guard case .fresh = wc.current.tabs[1].harnessBody?.binding else {
        return XCTFail("未発見会話は .fresh になる")
      }
      let body = try XCTUnwrap(wc.current.tabs[1].harnessBody)
      XCTAssertEqual(body.stash.items, [.init(seq: 2, text: "stash")])
      let composer = try XCTUnwrap(wc.harnessHost(of: body)?.streamModel?.composer)
      composer.setComposerFocused(true)
      XCTAssertEqual(composer.draft, "/model")
      XCTAssertFalse(composer.isSlashPopupOpen)
      composer.updateDraftFromUser(" \0\n\t")
      wc.harnessConversationStore.flushPendingComposerDrafts()
      XCTAssertNil(
        try wc.harnessConversationStore.loadComposerDraft(scope: .conversation(missingId)))
      composer.updateDraftFromUser("/model")
      XCTAssertTrue(composer.isSlashPopupOpen)

      wc.session.select(2)
      guard case .unavailable(.corruptConversation) = wc.current.tabs[2].harnessBody?.binding
      else {
        return XCTFail("個別破損会話は .unavailable(.corruptConversation) になる")
      }

      wc.session.flushSave()
      let saved = try XCTUnwrap(WorkspacePersistence.load())
      XCTAssertEqual(
        saved.workspaces[0].tabs[2], corruptState,
        ".unavailable でも保存時に TabState を失わない")
    }

    let blocker = HarnessConversationStore.open(pruneOnOpen: false)
    defer { blocker.close() }
    try writeSingleWorkspace(dir: dir, tabs: [.harness(cwd: dir, conversationId: lockedId)])
    let wc2 = WindowController(window: OrbeWindowFake())
    defer { wc2.session.finalizeHarnessForTermination() }
    guard case .unavailable(.databaseUnavailable) = wc2.current.tabs[0].harnessBody?.binding else {
      return XCTFail("排他ロック競合時は .unavailable(.databaseUnavailable) になる")
    }
  }

  func testResumeConnectorFailurePreservesSavedAndClosureWhileSuccessAttachesHub() throws {
    let dir = try makeDir("resume-ok-fail")
    let failId = UUID()
    let okId = UUID()
    do {
      let store = HarnessConversationStore.open(pruneOnOpen: false)
      defer { store.close() }
      seedConversation(in: store, id: failId, cwd: dir, title: "失敗会話", closedAt: baseTime)
      seedConversation(in: store, id: okId, cwd: dir, title: "成功会話")
    }

    try writeWorkspaces(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0,
        workspaces: [
          WorkspaceState(
            name: "main", rootPath: dir, activeTab: 0,
            tabs: [
              .harness(cwd: dir, conversationId: failId),
              .harness(cwd: dir, conversationId: okId),
            ])
        ]))

    let wc = WindowController(window: OrbeWindowFake()) { saved, _, _, registry in
      if saved.id == failId.uuidString {
        throw DummyResumeError()
      }
      return try await registry.openResumed(
        conversationId: saved.id,
        options: Support.makeResumeOptions())
    }
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }

    let failTab = wc.current.tabs[0]
    pumpMain(
      until: {
        guard case .saved(_, let err) = failTab.harnessBody?.binding else { return false }
        return err != nil
      },
      "接続失敗後の failure 反映")
    let reloadedFail = try wc.harnessConversationStore.loadConversation(id: failId.uuidString)
    XCTAssertNotNil(reloadedFail.closure, "親 ACP 接続失敗時は clearClosure されない")

    let okTab = wc.current.tabs[1]
    wc.session.select(.tab(okTab))
    pumpMain(
      until: {
        guard case .live = okTab.harnessBody?.binding else { return false }
        return true
      },
      "接続成功後の .live 遷移")
  }

  func testLateResumeHubAfterTabCloseOrTerminationIsShutDownImmediately() throws {
    let dir = try makeDir("resume-late")
    let closedId = UUID()
    let termId = UUID()
    do {
      let store = HarnessConversationStore.open(pruneOnOpen: false)
      defer { store.close() }
      seedConversation(in: store, id: closedId, cwd: dir, title: "閉鎖レース")
      seedConversation(in: store, id: termId, cwd: dir, title: "終了レース")
    }

    let closedGate = AsyncGate()
    let closedStarted = LockedBox(false)
    let closedReturned = LockedBox(false)
    let termGate = AsyncGate()
    let termStarted = LockedBox(false)
    let termReturned = LockedBox(false)

    try writeSingleWorkspace(
      dir: dir,
      tabs: [
        .harness(cwd: dir, conversationId: closedId),
        .harness(cwd: dir, conversationId: termId),
      ])

    let wc = WindowController(window: OrbeWindowFake()) { saved, _, _, registry in
      let hub = try await registry.openResumed(
        conversationId: saved.id,
        options: Support.makeResumeOptions())
      if saved.id == closedId.uuidString {
        closedStarted.set(true)
        _ = await closedGate.wait(resumeOnCancel: false)
        closedReturned.set(true)
      } else {
        termStarted.set(true)
        _ = await termGate.wait(resumeOnCancel: false)
        termReturned.set(true)
      }
      return hub
    }
    defer {
      closedGate.release()
      termGate.release()
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }

    let closedTab = wc.current.tabs[0]
    pumpMain(until: { closedStarted.get() }, "閉鎖レース用 connector 到達")
    wc.session.closeTab(closedTab, origin: .controlAPI)
    assertLateHubDiscarded(
      tab: closedTab, id: closedId, gate: closedGate, returned: closedReturned, in: wc)

    let termTab = wc.current.tabs[0]
    pumpMain(until: { termStarted.get() }, "終了レース用 connector 到達")
    wc.session.beginTerminationGuard()
    assertLateHubDiscarded(
      tab: termTab, id: termId, gate: termGate, returned: termReturned, in: wc)
  }

  private func assertLateHubDiscarded(
    tab: WorkspaceTab, id: UUID, gate: AsyncGate, returned: LockedBox<Bool>,
    in wc: WindowController
  ) {
    gate.release()
    pumpMain(until: { returned.get() }, "遅着 connector 復帰")
    nextTurn()
    pumpMain(
      until: { !wc.harnessHubRegistry.openConversationIds.contains(id.uuidString) },
      "遅着 hub の回収")
    if case .live = tab.harnessBody?.binding { XCTFail("遅着 hub をアタッチしない") }
    XCTAssertNil(tab.harnessBody?.resumeTask)
  }
}
