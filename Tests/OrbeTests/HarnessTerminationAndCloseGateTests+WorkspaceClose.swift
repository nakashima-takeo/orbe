import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ハーネス確認シートのキャンセル解放、`closeWorkspace` の 2 段シートおよび未確認文書・版番号照合、
/// 終了確定後の閉鎖遮断（入口・シート再評価）、閉鎖時 `workspace_root_path` の一致限定更新を守る。
extension HarnessTerminationAndCloseGateTests {
  private func seedConversationRow(
    id: UUID,
    workspaceId: UUID,
    workspaceRootPath: String,
    title: String
  ) {
    let store = HarnessConversationStore.open(pruneOnOpen: false)
    defer { store.close() }
    let now = Date(timeIntervalSince1970: 1_760_000_000)
    XCTAssertTrue(
      store.syncConversation(
        .init(
          conversationId: id.uuidString, cwd: repo.root, workspaceId: workspaceId,
          workspaceRootPath: workspaceRootPath, title: title, createdAt: now, updatedAt: now,
          clearClosure: false,
          sessions: [
            .init(
              id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
              model: "fake-small", agentSessionId: "a1", startSeq: 0,
              newEntries: [.message(text: "hi")])
          ])))
  }

  /// タブ閉鎖・workspace 削除のハーネス確認シートをキャンセルすると状態が保たれ、`isConfirmingClose` が解放され再閉鎖できる。
  func testCancelBusyHarnessSheetPreservesTabAndWorkspaceAndAllowsRetry() throws {
    let wc = try restoreWorkspaces([
      WorkspaceState(
        name: "ws1", rootPath: repo.root, activeTab: 0,
        tabs: [.harness(cwd: repo.root, conversationId: UUID())]),
      WorkspaceState(
        name: "ws2", rootPath: repo.root, activeTab: 0,
        tabs: [.harness(cwd: repo.root, conversationId: UUID())]),
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let ws1 = wc.workspaces[0]
    let tab1 = ws1.tabs[0]
    let (hub1, _) = try attachBusyHub(to: tab1, in: wc, workspace: ws1, permissionTitle: "c-tab")
    wc.closeTab(tab1, origin: .gesture)
    let tabSheet = try XCTUnwrap(wc.window.attachedSheet)
    wc.window.endSheet(tabSheet, returnCode: .alertSecondButtonReturn)
    XCTAssertFalse(wc.isConfirmingClose)
    XCTAssertFalse(hub1.isClosing, "キャンセル時はハブを停止しない")
    XCTAssertEqual(ws1.tabs.count, 1, "キャンセル時はタブが残る")

    wc.closeTab(tab1, origin: .gesture)
    wc.window.endSheet(try XCTUnwrap(wc.window.attachedSheet), returnCode: .alertFirstButtonReturn)
    XCTAssertTrue(ws1.tabs.isEmpty, "再閉鎖できる")

    let ws2 = wc.workspaces[1]
    let (hub2, _) = try attachBusyHub(
      to: ws2.tabs[0], in: wc, workspace: ws2, permissionTitle: "c-ws")
    let ws2Idx = try XCTUnwrap(wc.workspaces.firstIndex { $0 === ws2 })
    wc.closeWorkspace(ws2Idx, origin: .gesture)
    let wsSheet = try XCTUnwrap(wc.window.attachedSheet)
    wc.window.endSheet(wsSheet, returnCode: .alertSecondButtonReturn)
    XCTAssertFalse(wc.isConfirmingClose)
    XCTAssertFalse(hub2.isClosing, "キャンセル時はハブを停止しない")
    XCTAssertTrue(wc.workspaces.contains { $0 === ws2 }, "キャンセル時は WS が残る")

    wc.closeWorkspace(ws2Idx, origin: .gesture)
    wc.window.endSheet(try XCTUnwrap(wc.window.attachedSheet), returnCode: .alertFirstButtonReturn)
    XCTAssertFalse(wc.workspaces.contains { $0 === ws2 }, "再削除できる")
  }

  /// `closeWorkspace`（`.gesture`）の 2 段シートで、破棄済み文書 A を上書き保存せず文書 B のみ保存して閉じる。
  func testGestureCloseWorkspaceTwoStageDoesNotSaveDiscardedDocumentAndSavesSecond() throws {
    try repo.write("b.txt", "orig-b\n")
    let wc = try restoreWorkspaces([
      WorkspaceState(name: "keep", rootPath: repo.root, activeTab: 0, tabs: []),
      WorkspaceState(
        name: "target", rootPath: repo.root, activeTab: 0,
        tabs: [.harness(cwd: repo.root, conversationId: UUID())]),
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let target = wc.workspaces[1]
    let tab = target.tabs[0]
    _ = try attachBusyHub(to: tab, in: wc, workspace: target, permissionTitle: "ws-2stage")
    let docA = try tab.group.editor.open(repo.url("a.txt"), as: .pinned)
    edit(docA, "DISCARD-")

    wc.closeWorkspace(1, origin: .gesture)
    // 1 枚目: 未保存シートで「保存しない」。
    wc.window.endSheet(try XCTUnwrap(wc.window.attachedSheet), returnCode: .alertSecondButtonReturn)
    // 2 枚目: ハーネス確認シート待機中に文書 B が汚れる。
    let busySheet = try XCTUnwrap(wc.window.attachedSheet, "WS 削除でも 2 枚目ハーネス確認が出る")
    let docB = try tab.group.editor.open(repo.url("b.txt"), as: .pinned)
    edit(docB, "SAVE-")
    wc.window.endSheet(busySheet, returnCode: .alertFirstButtonReturn)

    let reconfirm = try XCTUnwrap(wc.window.attachedSheet, "新規未保存文書 B の再確認シートが出る")
    wc.window.endSheet(reconfirm, returnCode: .alertFirstButtonReturn)

    XCTAssertEqual(try String(contentsOf: repo.url("a.txt"), encoding: .utf8), "one\n")
    XCTAssertEqual(try String(contentsOf: repo.url("b.txt"), encoding: .utf8), "SAVE-orig-b\n")
    XCTAssertFalse(wc.workspaces.contains { $0 === target })
  }

  /// `closeWorkspace`（`.gesture`）でも、保存後再編集と破棄後追加編集の双方で再確認シートが出る。
  func testGestureCloseWorkspaceReconfirmsAfterSaveAndAfterDiscardEdits() throws {
    let wc = try restoreWorkspaces([
      WorkspaceState(name: "keep", rootPath: repo.root, activeTab: 0, tabs: []),
      WorkspaceState(
        name: "save-ws", rootPath: repo.root, activeTab: 0,
        tabs: [.harness(cwd: repo.root, conversationId: UUID())]),
      WorkspaceState(
        name: "discard-ws", rootPath: repo.root, activeTab: 0,
        tabs: [.harness(cwd: repo.root, conversationId: UUID())]),
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    // 1. 保存後の再編集。
    let saveWs = wc.workspaces[1]
    _ = try attachBusyHub(to: saveWs.tabs[0], in: wc, workspace: saveWs, permissionTitle: "ws-s")
    let docS = try saveWs.tabs[0].group.editor.open(repo.url("a.txt"), as: .pinned)
    edit(docS, "S1-")
    wc.closeWorkspace(1, origin: .gesture)
    wc.window.endSheet(try XCTUnwrap(wc.window.attachedSheet), returnCode: .alertFirstButtonReturn)
    let busyS = try XCTUnwrap(wc.window.attachedSheet)
    edit(docS, "S2-")
    wc.window.endSheet(busyS, returnCode: .alertFirstButtonReturn)
    let reconfirmS = try XCTUnwrap(wc.window.attachedSheet, "WS 保存後再編集で再確認が出る")
    wc.window.endSheet(reconfirmS, returnCode: .alertSecondButtonReturn)
    XCTAssertFalse(wc.workspaces.contains { $0 === saveWs })

    // 2. 破棄後の追加編集。
    let discardWs = try XCTUnwrap(wc.workspaces.first { $0.name == "discard-ws" })
    let discardIdx = try XCTUnwrap(wc.workspaces.firstIndex { $0 === discardWs })
    _ = try attachBusyHub(
      to: discardWs.tabs[0], in: wc, workspace: discardWs, permissionTitle: "ws-d")
    let docD = try discardWs.tabs[0].group.editor.open(repo.url("a.txt"), as: .pinned)
    edit(docD, "D1-")
    wc.closeWorkspace(discardIdx, origin: .gesture)
    wc.window.endSheet(try XCTUnwrap(wc.window.attachedSheet), returnCode: .alertSecondButtonReturn)
    let busyD = try XCTUnwrap(wc.window.attachedSheet)
    edit(docD, "D2-")
    wc.window.endSheet(busyD, returnCode: .alertFirstButtonReturn)
    let reconfirmD = try XCTUnwrap(wc.window.attachedSheet, "WS 破棄後追加編集で再確認が出る")
    wc.window.endSheet(reconfirmD, returnCode: .alertSecondButtonReturn)
    XCTAssertFalse(wc.workspaces.contains { $0 === discardWs })
  }

  /// 終了確定後は `closeTab` / `closeWorkspace` を入口およびシート待機後再評価で遮断し、閉鎖マークを付けない。
  func testTerminationGuardBlocksCloseTabAndWorkspaceAtEntryAndDuringSheet() throws {
    let (tabId, wsConvId) = (UUID(), UUID())
    let wc = try restoreWorkspaces([
      WorkspaceState(
        name: "ws1", rootPath: repo.root, activeTab: 0,
        tabs: [.harness(cwd: repo.root, conversationId: tabId)]),
      WorkspaceState(
        name: "ws2", rootPath: repo.root, activeTab: 0,
        tabs: [.harness(cwd: repo.root, conversationId: wsConvId)]),
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let ws1 = wc.workspaces[0]
    let ws2 = wc.workspaces[1]
    _ = try attachBusyHub(to: ws1.tabs[0], in: wc, workspace: ws1, permissionTitle: "t-term")
    _ = try attachBusyHub(to: ws2.tabs[0], in: wc, workspace: ws2, permissionTitle: "w-term")

    // シート待機中に終了確定 → 応答しても中止されフラグ解放・閉鎖マーク無し。
    wc.closeTab(ws1.tabs[0], origin: .gesture)
    let tabSheet = try XCTUnwrap(wc.window.attachedSheet)
    wc.beginTerminationGuard()
    wc.window.endSheet(tabSheet, returnCode: .alertFirstButtonReturn)
    XCTAssertFalse(wc.isConfirmingClose)
    XCTAssertEqual(ws1.tabs.count, 1, "シート中終了確定でタブを閉じない")
    XCTAssertNil(try wc.harnessConversationStore.loadConversation(id: tabId.uuidString).closure)

    // 終了確定後の入口遮断（.gesture / .controlAPI とも）。
    wc.closeTab(ws1.tabs[0], origin: .gesture)
    wc.closeTab(ws1.tabs[0], origin: .controlAPI)
    XCTAssertNil(wc.window.attachedSheet)
    XCTAssertEqual(ws1.tabs.count, 1)

    wc.closeWorkspace(1, origin: .gesture)
    wc.closeWorkspace(1, origin: .controlAPI)
    XCTAssertNil(wc.window.attachedSheet)
    XCTAssertTrue(wc.workspaces.contains { $0 === ws2 })
    XCTAssertNil(try wc.harnessConversationStore.loadConversation(id: wsConvId.uuidString).closure)
  }

  /// 閉鎖時（タブ閉鎖・workspace 削除）の `workspace_root_path` は DB 上の `workspace_id` 一致かつ非空のときのみ更新する。
  func testClosureWorkspaceRootPathUpdatesOnlyWhenWorkspaceIdMatches() throws {
    let ws1Id = UUID()
    let ws2Id = UUID()
    let foreignId = UUID()
    let (matchTab, foreignTab, dormantTab, matchWs, foreignWs) = (
      UUID(), UUID(), UUID(), UUID(), UUID()
    )
    seedConversationRow(id: matchTab, workspaceId: ws1Id, workspaceRootPath: "/old-1", title: "m1")
    seedConversationRow(
      id: foreignTab, workspaceId: foreignId, workspaceRootPath: "/foreign-1", title: "f1")
    seedConversationRow(
      id: dormantTab, workspaceId: ws1Id, workspaceRootPath: "/dormant-1", title: "d1")
    seedConversationRow(id: matchWs, workspaceId: ws2Id, workspaceRootPath: "/old-2", title: "m2")
    seedConversationRow(
      id: foreignWs, workspaceId: foreignId, workspaceRootPath: "/foreign-2", title: "f2")

    let wc = try restoreWorkspaces([
      WorkspaceState(
        name: "ws1", rootPath: "/new-root-1", activeTab: 0,
        tabs: [
          .harness(cwd: repo.root, conversationId: matchTab),
          .harness(cwd: repo.root, conversationId: foreignTab),
          .harness(cwd: repo.root, conversationId: dormantTab),
        ],
        id: ws1Id),
      WorkspaceState(
        name: "ws2", rootPath: "/new-root-2", activeTab: 0,
        tabs: [
          .harness(cwd: repo.root, conversationId: matchWs),
          .harness(cwd: repo.root, conversationId: foreignWs),
        ],
        id: ws2Id),
    ])
    defer { wc.finalizeHarnessForTermination() }

    // ws1: dormantTab を非選択・休眠のまま先に閉じ、matchTab（初期選択で再結合済み）と foreignTab（選択で再結合）を閉じる。
    let tMatch = wc.workspaces[0].tabs[0]
    let tForeign = wc.workspaces[0].tabs[1]
    let tDormant = wc.workspaces[0].tabs[2]
    guard case .dormant = tDormant.harnessBody?.binding else {
      return XCTFail("前提: tDormant は休眠状態")
    }
    wc.closeTab(tDormant, origin: .controlAPI)
    wc.select(.tab(tForeign))
    wc.closeTab(tMatch, origin: .controlAPI)
    wc.closeTab(tForeign, origin: .controlAPI)

    let savedMatchTab = try wc.harnessConversationStore.loadConversation(id: matchTab.uuidString)
    let savedForeignTab = try wc.harnessConversationStore.loadConversation(
      id: foreignTab.uuidString)
    let savedDormantTab = try wc.harnessConversationStore.loadConversation(
      id: dormantTab.uuidString)
    XCTAssertEqual(savedMatchTab.workspaceRootPath, "/new-root-1", "workspace_id 一致時は更新")
    XCTAssertEqual(savedForeignTab.workspaceRootPath, "/foreign-1", "異 workspace_id は保持")
    XCTAssertEqual(savedForeignTab.closure?.origin, .controlAPI)
    XCTAssertEqual(savedDormantTab.workspaceRootPath, "/new-root-1", "休眠でも一致時は更新")
    XCTAssertEqual(savedDormantTab.closure?.origin, .controlAPI)

    // ws2: 両タブを選択して再結合したうえで workspace ごと削除。
    wc.switchWorkspace(to: 1)
    wc.select(.tab(wc.workspaces[1].tabs[1]))
    wc.closeWorkspace(1, origin: .controlAPI)

    let savedMatchWs = try wc.harnessConversationStore.loadConversation(id: matchWs.uuidString)
    let savedForeignWs = try wc.harnessConversationStore.loadConversation(id: foreignWs.uuidString)
    XCTAssertEqual(savedMatchWs.workspaceRootPath, "/new-root-2", "WS 削除でも一致時は更新")
    XCTAssertEqual(savedForeignWs.workspaceRootPath, "/foreign-2", "WS 削除でも不一致時は保持")
    XCTAssertEqual(savedForeignWs.closure?.origin, .controlAPI)
  }

  private struct ClosureRootCase {
    let id = UUID()
    let ws: UUID
    let seed: String
    let expected: String
    var corrupt = false
    let label: String
  }

  private func seedClosureRootCases(_ cases: [ClosureRootCase]) throws {
    for item in cases {
      seedConversationRow(
        id: item.id, workspaceId: item.ws, workspaceRootPath: item.seed, title: item.seed)
    }
    let dbURL = try harnessConversationsFolder().appendingPathComponent("db.sqlite")
    for item in cases where item.corrupt {
      try SQLiteDatabase(url: dbURL).run(
        "UPDATE entries SET payload_json = '{\"type\":\"unknown\"}' WHERE conversation_id = ?",
        [.text(item.id.uuidString)])
    }
  }

  /// 異 `workspace_id` の休眠タブ・`.unavailable` タブ・`.live` ハブ閉鎖、および休眠タブを含む WS 削除で
  /// DB 側 `workspace_id` 一致時のみ `workspace_root_path` を更新し、全件に閉鎖記録を残す。
  func testClosureWorkspaceRootPathForDormantForeignUnavailableAndLiveTabs() throws {
    let (ws1Id, ws2Id, foreignId) = (UUID(), UUID(), UUID())
    let cases: [ClosureRootCase] = [
      .init(ws: foreignId, seed: "/df", expected: "/df", label: "異 WS 休眠タブは保持"),
      .init(ws: ws1Id, seed: "/um", expected: "/root-1", corrupt: true, label: "同 WS 破損は更新"),
      .init(ws: foreignId, seed: "/uf", expected: "/uf", corrupt: true, label: "異 WS 破損は保持"),
      .init(ws: ws1Id, seed: "/lm", expected: "/root-1", label: "同 WS .live は更新"),
      .init(ws: foreignId, seed: "/lf", expected: "/lf", label: "異 WS .live は保持"),
      .init(ws: ws2Id, seed: "/wdm", expected: "/root-2", label: "同 WS 休眠 WS 削除は更新"),
      .init(ws: foreignId, seed: "/wdf", expected: "/wdf", label: "異 WS 休眠 WS 削除は保持"),
    ]
    try seedClosureRootCases(cases)

    let ws1Tabs: [TabState] =
      [.terminal(cwd: repo.root)]
      + cases[0..<5].map { .harness(cwd: repo.root, conversationId: $0.id) }
    let ws2Tabs = cases[5..<7].map { TabState.harness(cwd: repo.root, conversationId: $0.id) }
    let wc = try restoreWorkspaces(
      [
        WorkspaceState(name: "ws1", rootPath: "/root-1", activeTab: 0, tabs: ws1Tabs, id: ws1Id),
        WorkspaceState(name: "ws2", rootPath: "/root-2", activeTab: 0, tabs: ws2Tabs, id: ws2Id),
      ],
      harnessResumeConnector: { saved, _, _, registry in
        try await registry.openResumed(saved: saved, options: Support.makeResumeOptions())
      }
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let tabs = wc.workspaces[0].tabs
    wc.closeTab(tabs[1], origin: .controlAPI)
    for tab in [tabs[2], tabs[3]] {
      wc.select(.tab(tab))
      guard case .unavailable(.corruptConversation) = tab.harnessBody?.binding else {
        return XCTFail("前提: 個別破損会話は .unavailable")
      }
      wc.closeTab(tab, origin: .controlAPI)
    }
    for tab in [tabs[4], tabs[5]] {
      wc.select(.tab(tab))
      pumpMain(
        until: {
          if case .live = tab.harnessBody?.binding { return true }
          return false
        },
        timeout: Support.timeout, "再開接続で .live になる")
      wc.closeTab(tab, origin: .controlAPI)
    }
    wc.closeWorkspace(1, origin: .controlAPI)

    let byId = Dictionary(
      uniqueKeysWithValues: try wc.harnessConversationStore.listConversations().map { ($0.id, $0) })
    for item in cases {
      let summary = try XCTUnwrap(byId[item.id.uuidString], item.label)
      XCTAssertEqual(summary.workspaceRootPath, item.expected, item.label)
      XCTAssertEqual(summary.closure?.origin, .controlAPI, "\(item.label)（閉鎖記録あり）")
    }
  }
}
