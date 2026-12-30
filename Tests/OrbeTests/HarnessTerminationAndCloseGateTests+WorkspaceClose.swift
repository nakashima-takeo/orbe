import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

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
              id: "s1", seq: 1, kind: .claude, parentId: nil, agent: nil, agentSource: nil,
              model: "fake-small", agentSessionId: "a1", startSeq: 0,
              newEntries: [.message(text: "hi")])
          ])))
  }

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
    wc.showWorkspacePalette()
    nextTurn()
    try wc.requestWorkspaceCloseFromPalette(ws2.name)
    let wsSheet = try XCTUnwrap(wc.window.attachedSheet)
    wc.window.endSheet(wsSheet, returnCode: .alertSecondButtonReturn)
    try wc.assertWorkspacePaletteRefocused()
    try wc.assertCloseSelected(for: ws2.name)
    XCTAssertFalse(wc.isConfirmingClose)
    XCTAssertFalse(hub2.isClosing, "キャンセル時はハブを停止しない")
    XCTAssertTrue(wc.workspaces.contains { $0 === ws2 }, "キャンセル時は WS が残る")

    try XCTUnwrap(wc.model.workspacePalette).render.onActivate()
    wc.window.endSheet(try XCTUnwrap(wc.window.attachedSheet), returnCode: .alertFirstButtonReturn)
    XCTAssertFalse(wc.workspaces.contains { $0 === ws2 }, "再削除できる")
  }

  func testGestureCloseWorkspaceTwoStageDoesNotSaveDiscardedDocumentAndSavesSecond() throws {
    try repo.write("b.txt", "orig-b\n")
    let wc = try restoreWorkspaces(
      [
        WorkspaceState(name: "origin", rootPath: repo.root, activeTab: 0, tabs: []),
        WorkspaceState(
          name: "target", rootPath: repo.root, activeTab: 0,
          tabs: [.harness(cwd: repo.root, conversationId: UUID())]),
        WorkspaceState(name: "keep", rootPath: repo.root, activeTab: 0, tabs: []),
      ], active: 2)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let target = wc.workspaces[1]
    let tab = target.tabs[0]
    _ = try attachBusyHub(to: tab, in: wc, workspace: target, permissionTitle: "ws-2stage")
    let docA = try wc.faces(of: tab.group).editor.open(repo.url("a.txt"), as: .pinned)
    edit(docA, "DISCARD-")

    wc.showWorkspacePalette()
    nextTurn()
    try wc.requestWorkspaceCloseFromPalette(target.name)
    try wc.assertCloseSelected(for: target.name)
    wc.window.endSheet(try XCTUnwrap(wc.window.attachedSheet), returnCode: .alertSecondButtonReturn)
    let busySheet = try XCTUnwrap(wc.window.attachedSheet, "WS 削除でも 2 枚目ハーネス確認が出る")
    try wc.assertCloseSelected(for: target.name)
    let docB = try wc.faces(of: tab.group).editor.open(repo.url("b.txt"), as: .pinned)
    edit(docB, "SAVE-")
    wc.window.endSheet(busySheet, returnCode: .alertFirstButtonReturn)

    let reconfirm = try XCTUnwrap(wc.window.attachedSheet, "新規未保存文書 B の再確認シートが出る")
    try wc.assertCloseSelected(for: target.name)
    wc.window.endSheet(reconfirm, returnCode: .alertFirstButtonReturn)

    XCTAssertEqual(try String(contentsOf: repo.url("a.txt"), encoding: .utf8), "one\n")
    XCTAssertEqual(try String(contentsOf: repo.url("b.txt"), encoding: .utf8), "SAVE-orig-b\n")
    XCTAssertFalse(wc.workspaces.contains { $0 === target })
    try wc.assertActiveWorkspaceSelected()
  }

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

    let saveWs = wc.workspaces[1]
    _ = try attachBusyHub(to: saveWs.tabs[0], in: wc, workspace: saveWs, permissionTitle: "ws-s")
    let docS = try wc.faces(of: saveWs.tabs[0].group).editor.open(repo.url("a.txt"), as: .pinned)
    edit(docS, "S1-")
    wc.closeWorkspace(1, origin: .gesture)
    wc.window.endSheet(try XCTUnwrap(wc.window.attachedSheet), returnCode: .alertFirstButtonReturn)
    let busyS = try XCTUnwrap(wc.window.attachedSheet)
    edit(docS, "S2-")
    wc.window.endSheet(busyS, returnCode: .alertFirstButtonReturn)
    let reconfirmS = try XCTUnwrap(wc.window.attachedSheet, "WS 保存後再編集で再確認が出る")
    wc.window.endSheet(reconfirmS, returnCode: .alertSecondButtonReturn)
    XCTAssertFalse(wc.workspaces.contains { $0 === saveWs })

    let discardWs = try XCTUnwrap(wc.workspaces.first { $0.name == "discard-ws" })
    let discardIdx = try XCTUnwrap(wc.workspaces.firstIndex { $0 === discardWs })
    _ = try attachBusyHub(
      to: discardWs.tabs[0], in: wc, workspace: discardWs, permissionTitle: "ws-d")
    let docD = try wc.faces(of: discardWs.tabs[0].group).editor.open(repo.url("a.txt"), as: .pinned)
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

    wc.closeTab(ws1.tabs[0], origin: .gesture)
    let tabSheet = try XCTUnwrap(wc.window.attachedSheet)
    wc.beginTerminationGuard()
    wc.window.endSheet(tabSheet, returnCode: .alertFirstButtonReturn)
    XCTAssertFalse(wc.isConfirmingClose)
    XCTAssertEqual(ws1.tabs.count, 1, "シート中終了確定でタブを閉じない")
    XCTAssertNil(try wc.harnessConversationStore.loadConversation(id: tabId.uuidString).closure)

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

    try Support.trust(repo.root, in: wc.harnessConfigStore)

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
