import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 休眠ハーネスタブの選択時 DB 再結合（正本 `cwd` 収束・異 `workspace_id` 許容・異常分類・
/// `harnessResumeConnector` の成功/失敗/遅着回収）を守る。
extension HarnessTabRestoreTests {
  private struct DummyResumeError: LocalizedError {
    var errorDescription: String? { "resume boom" }
  }

  /// 選択時に 1 回だけ DB 再結合し、別 `workspace_id` を書き換えず許容・タイトル通知・正本 `cwd` へ連と保存を収束させる。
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
    defer { wc.finalizeHarnessForTermination() }

    var scheduledSave = false
    wc.saveDelay.schedule = { _, _ in scheduledSave = true }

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

    wc.select(.tab(harnessTab))

    guard case .saved(let saved, let resumeError) = harnessTab.harnessBody?.binding else {
      return XCTFail("選択後は .saved に再結合される")
    }
    XCTAssertNil(resumeError)
    XCTAssertEqual(saved.workspaceId, foreignWsId, "DB の workspace_id を書き換えず許容する")
    XCTAssertEqual(harnessTab.cwd, canonicalDir, "DB 正本 cwd へ更新される")
    XCTAssertTrue(harnessTab.group === canonicalTerminal.group, "正本 cwd の既存連へ移る")
    XCTAssertEqual(harnessTab.reportedTitle, "設計メモ")
    XCTAssertTrue(scheduledSave, "cwd 乖離収束で保存予約される")

    let response = try XCTUnwrap(w.nextResponse())
    let event = try XCTUnwrap((response["result"] as? [String: Any])?["event"] as? [String: Any])
    XCTAssertEqual(event["value"] as? String, "設計メモ", "初回再結合で title イベントが流れる")

    let persisted = try wc.harnessConversationStore.loadConversation(id: convId.uuidString)
    XCTAssertEqual(persisted.workspaceId, foreignWsId, "DB 上の workspace_id も不変")

    // 再結合は 1 回限り（rebind 消費済みで再選択しても上書きされない）。
    harnessTab.harnessBody?.syncConversationTitle("更新後")
    wc.select(0)
    wc.select(.tab(harnessTab))
    XCTAssertEqual(harnessTab.reportedTitle, "更新後")
  }

  func writeSingleWorkspace(dir: String, tabs: [TabState]) throws {
    try writeWorkspaces(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0,
        workspaces: [WorkspaceState(name: "main", rootPath: dir, activeTab: 0, tabs: tabs)]))
  }

  /// 選択時 DB 再結合で未発見 → `.fresh`、個別破損 → `.corruptConversation`、DB ロック不可 → `.databaseUnavailable` へ写像する。
  func testSelectingDormantHarnessMapsMissingCorruptAndDatabaseUnavailable() throws {
    let dir = try makeDir("errors")
    let (missingId, corruptId, lockedId) = (UUID(), UUID(), UUID())
    do {
      let store = HarnessConversationStore.open(pruneOnOpen: false)
      defer { store.close() }
      seedConversation(in: store, id: corruptId, cwd: dir, title: "壊れ会話")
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
        .harness(cwd: dir, conversationId: corruptId, explicitTitle: "keep-me"),
      ])

    do {
      let wc = WindowController(window: OrbeWindowFake())
      defer { wc.finalizeHarnessForTermination() }

      wc.select(1)
      guard case .fresh = wc.current.tabs[1].harnessBody?.binding else {
        return XCTFail("未発見会話は .fresh になる")
      }

      wc.select(2)
      guard case .unavailable(.corruptConversation) = wc.current.tabs[2].harnessBody?.binding
      else {
        return XCTFail("個別破損会話は .unavailable(.corruptConversation) になる")
      }

      wc.flushSave()
      let saved = try XCTUnwrap(WorkspacePersistence.load())
      XCTAssertEqual(
        saved.workspaces[0].tabs[2],
        .harness(cwd: dir, conversationId: corruptId, explicitTitle: "keep-me"),
        ".unavailable でも保存時に TabState を失わない")
    }

    // 先行ストアが排他ロックを握っている状態では .databaseUnavailable になる。
    let blocker = HarnessConversationStore.open(pruneOnOpen: false)
    defer { blocker.close() }
    try writeSingleWorkspace(dir: dir, tabs: [.harness(cwd: dir, conversationId: lockedId)])
    let wc2 = WindowController(window: OrbeWindowFake())
    defer { wc2.finalizeHarnessForTermination() }
    guard case .unavailable(.databaseUnavailable) = wc2.current.tabs[0].harnessBody?.binding else {
      return XCTFail("排他ロック競合時は .unavailable(.databaseUnavailable) になる")
    }
  }

  /// `harnessResumeConnector` の失敗時は `.saved(..., resumeError:)` と DB 閉鎖マークを保ち、成功時は `.live(hub)` へ移る。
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
      wc.finalizeHarnessForTermination()
    }

    let failTab = wc.current.tabs[0]
    pumpMain(
      until: {
        guard case .saved(_, let err) = failTab.harnessBody?.binding else { return false }
        return err != nil
      },
      "接続失敗後の resumeError 反映")
    let reloadedFail = try wc.harnessConversationStore.loadConversation(id: failId.uuidString)
    XCTAssertNotNil(reloadedFail.closure, "親 ACP 接続失敗時は clearClosure されない")

    let okTab = wc.current.tabs[1]
    wc.select(.tab(okTab))
    pumpMain(
      until: {
        guard case .live = okTab.harnessBody?.binding else { return false }
        return true
      },
      "接続成功後の .live 遷移")
  }

  /// 接続完了前にタブ閉鎖または終了確定が走った場合、遅着 `hub` はアタッチされず即停止回収される。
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
      wc.finalizeHarnessForTermination()
    }

    let closedTab = wc.current.tabs[0]
    pumpMain(until: { closedStarted.get() }, "閉鎖レース用 connector 到達")
    wc.closeTab(closedTab, origin: .controlAPI)
    assertLateHubDiscarded(
      tab: closedTab, id: closedId, gate: closedGate, returned: closedReturned, in: wc)

    let termTab = wc.current.tabs[0]
    pumpMain(until: { termStarted.get() }, "終了レース用 connector 到達")
    wc.beginTerminationGuard()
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
