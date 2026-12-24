import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 破損 `workspaces.json` 起動時の会話 DB 回収抑止、遅着・不一致・未登録ハブの参照同一性照合付き回収、
/// 早期復帰時の `resumeTask` 解放、および終了確定後の `rebindHarnessTab` 抑止を守る。
extension HarnessTabRestoreTests {
  private func seedTitles(_ pairs: [(UUID, String)], cwd: String) {
    let store = HarnessConversationStore.open(pruneOnOpen: false)
    defer { store.close() }
    for (id, title) in pairs {
      seedConversation(in: store, id: id, cwd: cwd, title: title)
    }
  }

  /// 破損 `workspaces.json`（`.unusable`）の起動回は 101 件目以降の閉鎖済み会話を保持し、
  /// 空構成（`.absentOrEmpty`）の起動回は通常どおり回収する。
  func testUnusableWorkspacesSkipsPruneOnOpenWhileEmptyWorkspacesPrunes() throws {
    let dir = try makeDir("unusable-prune")
    let oldId = UUID()
    do {
      let store = HarnessConversationStore.open(pruneOnOpen: false)
      defer { store.close() }
      seedConversation(in: store, id: oldId, cwd: dir, title: "退避保護", closedAt: baseTime)
      for i in 0..<100 {
        seedConversation(
          in: store, id: UUID(), cwd: dir, title: "recent-\(i)",
          closedAt: baseTime.addingTimeInterval(TimeInterval(10 + i)))
      }
    }

    try Data("{broken".utf8).write(to: workspacesFile())
    do {
      let wc = WindowController(window: OrbeWindowFake())
      defer { wc.finalizeHarnessForTermination() }
      XCTAssertNoThrow(
        try wc.harnessConversationStore.loadConversation(id: oldId.uuidString),
        ".unusable 起動回は 101 件目以降の閉鎖済み会話を削除しない")
    }

    // 対の確認: 空構成（.absentOrEmpty）の起動回は 101 件目以降を回収する。
    let emptyJSON =
      #"{"version":\#(WorkspacePersistence.version),"activeWorkspace":0,"workspaces":[]}"#
    try Data(emptyJSON.utf8).write(to: workspacesFile())
    let wc2 = WindowController(window: OrbeWindowFake())
    defer { wc2.finalizeHarnessForTermination() }
    XCTAssertThrowsError(
      try wc2.harnessConversationStore.loadConversation(id: oldId.uuidString)
    ) { error in
      XCTAssertEqual(error as? HarnessStoreError, .conversationNotFound(oldId.uuidString))
    }
  }

  /// ジョブの会話を整理するときに残す会話。休眠中のタブも数え、前回のタブを読めなかった起動では、空ではなく不明にする。
  func testConversationsInTabsIncludeDormantTabsAndAreUnknownAfterAnUnusableFile() throws {
    let dir = try makeDir("conversations-in-tabs")
    let id = UUID()
    try writeSingleWorkspace(dir: dir, tabs: [.harness(cwd: dir, conversationId: id)])
    do {
      let wc = WindowController(window: OrbeWindowFake())
      defer { wc.finalizeHarnessForTermination() }
      XCTAssertEqual(wc.harnessRuntime.conversationsInTabs(), [id])
    }

    try Data("{broken".utf8).write(to: workspacesFile())
    let wc = WindowController(window: OrbeWindowFake())
    defer { wc.finalizeHarnessForTermination() }
    XCTAssertNil(wc.harnessRuntime.conversationsInTabs())
  }

  /// 旧タブ T1 の遅着 `hub1` が復帰しても、同一会話で再オープン済みの T2 の稼働中 `hub2` を巻き添え停止しない。
  func testLateResumeHubDoesNotShutDownReopenedHubForSameConversation() throws {
    let dir = try makeDir("reopen-race")
    let convId = UUID()
    seedTitles([(convId, "再オープン競合")], cwd: dir)
    try writeSingleWorkspace(dir: dir, tabs: [.harness(cwd: dir, conversationId: convId)])

    let (firstGate, firstStarted, firstReturned) = (AsyncGate(), LockedBox(false), LockedBox(false))
    var callCount = 0
    let wc = WindowController(window: OrbeWindowFake()) { saved, _, _, registry in
      callCount += 1
      let seq = callCount
      let hub = try await registry.openResumed(
        conversationId: saved.id, options: Support.makeResumeOptions())
      if seq == 1 {
        firstStarted.set(true)
        _ = await firstGate.wait(resumeOnCancel: false)
        firstReturned.set(true)
      }
      return hub
    }
    defer {
      firstGate.release()
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    pumpMain(until: { firstStarted.get() }, "T1 の connector 到達")
    wc.closeTab(wc.current.tabs[0], origin: .controlAPI)
    pumpMain(
      until: { !wc.harnessHubRegistry.openConversationIds.contains(convId.uuidString) },
      "hub1 の停止完了")

    let ref2 = try XCTUnwrap(
      wc.restoreDormantHarnessTab(cwd: dir, conversationId: convId, intoWorkspaceAt: 0))
    var hub2: HarnessHub?
    pumpMain(
      until: {
        guard case .live(let live) = ref2.tab.harnessBody?.binding else { return false }
        hub2 = live
        return true
      },
      "T2 が hub2 で再オープン完了")
    let liveHub2 = try XCTUnwrap(hub2)

    firstGate.release()
    pumpMain(until: { firstReturned.get() }, "T1 の遅着 hub1 復帰")
    nextTurn()

    XCTAssertFalse(liveHub2.isClosing, "再オープン済みの hub2 を停止しない")
    XCTAssertTrue(wc.harnessHubRegistry.activeHub(for: convId.uuidString) === liveHub2)
    guard case .live(let currentHub) = ref2.tab.harnessBody?.binding else {
      return XCTFail("T2 は .live(hub2) を維持する")
    }
    XCTAssertTrue(currentHub === liveHub2)
  }

  /// 異 `conversationId`・未登録孤立 `hub` を返した `connector` のハブはアタッチせず回収し、
  /// 既存の正規ハブは維持したまま `resumeTask` を解放する。
  func testResumeConnectorShutsDownMismatchedAndUnregisteredHubs() throws {
    let dir = try makeDir("hub-mismatch")
    let (convA, otherId, convB) = (UUID(), UUID(), UUID())
    seedTitles([(convA, "不一致A"), (convB, "未登録B")], cwd: dir)
    try writeSingleWorkspace(
      dir: dir,
      tabs: [
        .terminal(cwd: dir),
        .harness(cwd: dir, conversationId: convA),
        .harness(cwd: dir, conversationId: convB),
      ])

    var mismatchedHub: HarnessHub?
    var activeHubB: HarnessHub?
    var orphanHubB: HarnessHub?
    let wc = WindowController(window: OrbeWindowFake()) { saved, _, _, registry in
      if saved.id == convA.uuidString {
        let wrong = try await registry.openNew(
          Support.makeOptions(conversationId: otherId.uuidString))
        mismatchedHub = wrong
        return wrong
      }
      activeHubB = try await registry.openResumed(
        conversationId: saved.id, options: Support.makeResumeOptions())
      let orphan = try await HarnessHub.start(
        Support.makeOptions(conversationId: saved.id, store: nil))
      orphanHubB = orphan
      return orphan
    }
    defer {
      if let orphanHubB { Support.shutdown(orphanHubB) }
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let tabA = wc.current.tabs[1]
    wc.select(.tab(tabA))
    pumpMain(
      until: { mismatchedHub != nil && tabA.harnessBody?.resumeTask == nil },
      "異 conversationId の回収完了")
    XCTAssertTrue(mismatchedHub?.isClosing == true, "不一致 hub は停止回収される")
    if case .live = tabA.harnessBody?.binding { XCTFail("不一致 hub はアタッチしない") }
    pumpMain(
      until: { !wc.harnessHubRegistry.openConversationIds.contains(otherId.uuidString) },
      "不一致 hub がレジストリから除去される")

    let tabB = wc.current.tabs[2]
    wc.select(.tab(tabB))
    pumpMain(
      until: { orphanHubB != nil && tabB.harnessBody?.resumeTask == nil },
      "未登録孤立 hub の回収完了")
    XCTAssertTrue(orphanHubB?.isClosing == true, "未登録の孤立 hub は個別停止される")
    XCTAssertFalse(activeHubB?.isClosing == true, "同一 ID の正規稼働 hub は巻き込まない")
    XCTAssertTrue(wc.harnessHubRegistry.activeHub(for: convB.uuidString) === activeHubB)
    if case .live = tabB.harnessBody?.binding { XCTFail("未登録 hub はアタッチしない") }
  }

  /// 開始前にキャンセルされた `resumeTask` は `connector` を呼ばず `nil` 解放される。
  func testResumeTaskClearedOnEarlyCancellation() throws {
    let dir = try makeDir("resume-early-cancel")
    let convId = UUID()
    seedTitles([(convId, "キャンセル")], cwd: dir)
    try writeSingleWorkspace(
      dir: dir, tabs: [.terminal(cwd: dir), .harness(cwd: dir, conversationId: convId)])

    var called = false
    let wc = WindowController(window: OrbeWindowFake()) { saved, _, _, registry in
      called = true
      return try await registry.openResumed(
        conversationId: saved.id, options: Support.makeResumeOptions())
    }
    defer { wc.finalizeHarnessForTermination() }

    let tab = wc.current.tabs[1]
    wc.select(.tab(tab))
    let task = try XCTUnwrap(tab.harnessBody?.resumeTask)
    task.cancel()
    pumpMain(until: { tab.harnessBody?.resumeTask == nil }, "早期キャンセル後も resumeTask 解放")
    XCTAssertFalse(called, "開始前キャンセル時は connector を呼ばない")
  }

  /// 終了確定後に休眠ハーネスタブを選択しても DB 再結合・`cwd` 収束・再開接続を抑止する。
  func testSelectingDormantHarnessAfterTerminationSuppressesRebind() throws {
    let cachedDir = try makeDir("term-cached")
    let canonicalDir = try makeDir("term-canonical")
    let convId = UUID()
    seedTitles([(convId, "終了中会話")], cwd: canonicalDir)
    try writeSingleWorkspace(
      dir: cachedDir,
      tabs: [.terminal(cwd: cachedDir), .harness(cwd: cachedDir, conversationId: convId)])

    let connectorCalled = LockedBox(false)
    let wc = WindowController(window: OrbeWindowFake()) { saved, _, _, registry in
      connectorCalled.set(true)
      return try await registry.openResumed(
        conversationId: saved.id, options: Support.makeResumeOptions())
    }
    defer { wc.finalizeHarnessForTermination() }

    let harnessTab = wc.current.tabs[1]
    wc.beginTerminationGuard()
    wc.select(.tab(harnessTab))
    nextTurn()

    guard case .dormant = harnessTab.harnessBody?.binding else {
      return XCTFail("終了確定後は .dormant のまま再結合しない")
    }
    XCTAssertEqual(harnessTab.cwd, cachedDir, "cwd 収束しない")
    XCTAssertEqual(harnessTab.reportedTitle, "", "タイトル読込しない")
    XCTAssertFalse(connectorCalled.get(), "再開接続を起動しない")
    XCTAssertNil(harnessTab.harnessBody?.resumeTask)
  }
}
