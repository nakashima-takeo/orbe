import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessTerminationAndCloseGateTests {
  private func seedDormantConversation(id: UUID, title: String) {
    let store = HarnessConversationStore.open(pruneOnOpen: false)
    defer { store.close() }
    let now = Date(timeIntervalSince1970: 1_760_000_000)
    XCTAssertTrue(
      store.syncConversation(
        .init(
          conversationId: id.uuidString, cwd: repo.root, workspaceId: UUID(),
          workspaceRootPath: repo.root, title: title, createdAt: now, updatedAt: now,
          clearClosure: false,
          sessions: [
            .init(
              id: "s1", seq: 1, kind: .claude, parentId: nil, agent: nil, agentSource: nil,
              model: "fake-small", agentSessionId: "a1", startSeq: 0,
              newEntries: [.message(text: "hi")])
          ])))
  }

  func testGestureCloseTabTwoStageReentrySuppressionCancelAndDormantClosureTitle() throws {
    let (busyId, dormantId) = (UUID(), UUID())
    seedDormantConversation(id: dormantId, title: "本来の会話名")

    let wc = try restoreWorkspaces([
      WorkspaceState(
        name: "main", rootPath: repo.root, activeTab: 0,
        tabs: [.harness(cwd: repo.root, conversationId: busyId)]),
      WorkspaceState(
        name: "other", rootPath: repo.root, activeTab: 0,
        tabs: [.harness(cwd: repo.root, conversationId: dormantId)]),
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let dormantTab = wc.workspaces[1].tabs[0]
    wc.closeTab(dormantTab, origin: .gesture)
    XCTAssertNil(wc.window.attachedSheet, "休眠タブは確認不要")
    let dormantSaved = try wc.harnessConversationStore.loadConversation(id: dormantId.uuidString)
    XCTAssertEqual(dormantSaved.title, "本来の会話名")
    XCTAssertNil(dormantSaved.closure?.title)

    let busyTab = wc.workspaces[0].tabs[0]
    _ = try attachBusyHub(to: busyTab, in: wc, workspace: wc.workspaces[0], permissionTitle: "t1")
    let doc = try wc.faces(of: busyTab.group).editor.open(repo.url("a.txt"), as: .pinned)
    edit(doc)

    wc.closeTab(busyTab, origin: .gesture)
    let sheet1 = try XCTUnwrap(wc.window.attachedSheet)
    wc.closeTab(busyTab, origin: .gesture)
    wc.closeWorkspace(0, origin: .gesture)
    XCTAssertTrue(wc.window.attachedSheet === sheet1, "多重シートを起動しない")

    wc.window.endSheet(sheet1, returnCode: .alertThirdButtonReturn)
    XCTAssertNil(wc.window.attachedSheet)
    XCTAssertFalse(wc.isConfirmingClose)

    try repo.write("a.txt", "outside\n")
    wc.closeTab(busyTab, origin: .gesture)
    let sheetSaveFail = try XCTUnwrap(wc.window.attachedSheet)
    wc.window.endSheet(sheetSaveFail, returnCode: .alertFirstButtonReturn)
    XCTAssertFalse(wc.isConfirmingClose)

    wc.closeTab(busyTab, origin: .gesture)
    wc.window.endSheet(
      try XCTUnwrap(wc.window.attachedSheet), returnCode: .alertSecondButtonReturn)
    let harnessSheet = try XCTUnwrap(wc.window.attachedSheet, "2 枚目のハーネス確認が出る")
    edit(doc)
    wc.window.endSheet(harnessSheet, returnCode: .alertFirstButtonReturn)
    let reconfirm = try XCTUnwrap(wc.window.attachedSheet, "2 枚目の間の編集は、もう一度確かめる")
    wc.window.endSheet(reconfirm, returnCode: .alertSecondButtonReturn)
    XCTAssertNil(wc.window.attachedSheet)
    XCTAssertTrue(wc.workspaces[0].tabs.isEmpty)
  }

  func testGestureCloseTabReevaluatesSiblingDisappearanceAndIdleTransition() throws {
    let id1 = UUID()
    let id2 = UUID()
    let wc = try restoreWorkspaces([
      WorkspaceState(
        name: "main", rootPath: repo.root, activeTab: 0,
        tabs: [
          .harness(cwd: repo.root, conversationId: id1),
          .terminal(cwd: repo.root),
        ]),
      WorkspaceState(
        name: "second", rootPath: repo.root, activeTab: 0,
        tabs: [.harness(cwd: repo.root, conversationId: id2)]),
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let tab1 = wc.workspaces[0].tabs[0]
    let sibling = wc.workspaces[0].tabs[1]
    _ = try attachBusyHub(to: tab1, in: wc, workspace: wc.workspaces[0], permissionTitle: "sib")
    edit(try wc.faces(of: tab1.group).editor.open(repo.url("a.txt"), as: .pinned))

    wc.closeTab(tab1, origin: .gesture)
    let busySheet = try XCTUnwrap(wc.window.attachedSheet)
    wc.closeTab(sibling, origin: .controlAPI)
    wc.window.endSheet(busySheet, returnCode: .alertFirstButtonReturn)
    let unsavedSheet = try XCTUnwrap(
      wc.window.attachedSheet, "兄弟タブ消滅で未保存文書が露出し再確認が出る")
    wc.window.endSheet(unsavedSheet, returnCode: .alertSecondButtonReturn)
    XCTAssertTrue(wc.workspaces[0].tabs.isEmpty)

    let tab2 = wc.workspaces[1].tabs[0]
    let (hub2, inq2) = try attachBusyHub(
      to: tab2, in: wc, workspace: wc.workspaces[1], permissionTitle: "idle")
    edit(try wc.faces(of: tab2.group).editor.open(repo.url("a.txt"), as: .pinned))

    wc.closeTab(tab2, origin: .gesture)
    let firstSheet = try XCTUnwrap(wc.window.attachedSheet)
    try hub2.answer(inquiryId: inq2.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: hub2, atLeast: 1)
    wc.window.endSheet(firstSheet, returnCode: .alertSecondButtonReturn)
    XCTAssertNil(wc.window.attachedSheet, "アイドル化済みなので 2 枚目は出ない")
    XCTAssertTrue(wc.workspaces[1].tabs.isEmpty)
  }

  func testGestureCloseWorkspaceReevaluatesBlockerAndNormalizesEmptyRootPath() throws {
    let id1 = UUID()
    let id2 = UUID()
    let wc = try restoreWorkspaces([
      WorkspaceState(
        name: "ws1", rootPath: "", activeTab: 0,
        tabs: [.harness(cwd: repo.root, conversationId: id1)]),
      WorkspaceState(
        name: "ws2", rootPath: repo.root, activeTab: 0,
        tabs: [.harness(cwd: repo.root, conversationId: id2)]),
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let ws1 = wc.workspaces[0]
    let ws2 = wc.workspaces[1]
    _ = try attachBusyHub(to: ws1.tabs[0], in: wc, workspace: ws1, permissionTitle: "w1")
    _ = try attachBusyHub(to: ws2.tabs[0], in: wc, workspace: ws2, permissionTitle: "w2")

    let ws2Idx = try XCTUnwrap(wc.workspaces.firstIndex { $0 === ws2 })
    wc.closeWorkspace(ws2Idx, origin: .gesture)
    let ws2Sheet = try XCTUnwrap(wc.window.attachedSheet)
    let ws1Idx = try XCTUnwrap(wc.workspaces.firstIndex { $0 === ws1 })
    wc.closeWorkspace(ws1Idx, origin: .controlAPI)
    let saved1 = try wc.harnessConversationStore.loadConversation(id: id1.uuidString)
    XCTAssertEqual(saved1.closure?.origin, .controlAPI, "空 rootPath でも閉鎖記録が残る")

    wc.window.endSheet(ws2Sheet, returnCode: .alertFirstButtonReturn)
    XCTAssertFalse(wc.isConfirmingClose)
    XCTAssertTrue(wc.workspaces.contains { $0 === ws2 }, "最後の通常 WS になったら削除を中止する")
  }

  func testConfirmDiscardSaveSkipsWhenTargetGoneOrTerminating() throws {
    try repo.write("b.txt", "orig-b\n")
    try repo.write("c.txt", "orig-c\n")
    let wc = try restoreWorkspaces([
      WorkspaceState(
        name: "ws1", rootPath: repo.root, activeTab: 0,
        tabs: [.harness(cwd: repo.root, conversationId: UUID())]),
      WorkspaceState(
        name: "ws2", rootPath: repo.root, activeTab: 0,
        tabs: [.harness(cwd: repo.root, conversationId: UUID())]),
    ])
    defer { wc.finalizeHarnessForTermination() }

    let tab1 = wc.workspaces[0].tabs[0]
    edit(try wc.faces(of: tab1.group).editor.open(repo.url("a.txt"), as: .pinned), "GONE-")
    wc.closeTab(tab1, origin: .gesture)
    let goneSheet = try XCTUnwrap(wc.window.attachedSheet)
    wc.closeTab(tab1, origin: .controlAPI)
    wc.window.endSheet(goneSheet, returnCode: .alertFirstButtonReturn)
    XCTAssertFalse(wc.isConfirmingClose)
    XCTAssertEqual(try String(contentsOf: repo.url("a.txt"), encoding: .utf8), "one\n")

    let ws2 = wc.workspaces[1]
    edit(
      try wc.faces(of: ws2.tabs[0].group).editor.open(repo.url("b.txt"), as: .pinned), "BLOCKED-")
    wc.closeWorkspace(1, origin: .gesture)
    let wsSheet = try XCTUnwrap(wc.window.attachedSheet)
    wc.closeWorkspace(0, origin: .controlAPI)
    wc.window.endSheet(wsSheet, returnCode: .alertFirstButtonReturn)
    XCTAssertFalse(wc.isConfirmingClose)
    XCTAssertTrue(wc.workspaces.contains { $0 === ws2 })
    XCTAssertEqual(try String(contentsOf: repo.url("b.txt"), encoding: .utf8), "orig-b\n")

    let tab2 = ws2.tabs[0]
    edit(try wc.faces(of: tab2.group).editor.open(repo.url("c.txt"), as: .pinned), "TERM-")
    wc.closeTab(tab2, origin: .gesture)
    let termSheet = try XCTUnwrap(wc.window.attachedSheet)
    wc.beginTerminationGuard()
    wc.window.endSheet(termSheet, returnCode: .alertFirstButtonReturn)
    XCTAssertFalse(wc.isConfirmingClose)
    XCTAssertEqual(ws2.tabs.count, 1)
    XCTAssertEqual(try String(contentsOf: repo.url("c.txt"), encoding: .utf8), "orig-c\n")
  }

  func testConfirmDiscardSaveWritesOnlyIntersectionOfPresentedAndCurrentUnsaved() throws {
    try repo.write("b.txt", "orig-b\n")
    try repo.write("c.txt", "orig-c\n")
    let wc = try restoreWorkspaces([
      WorkspaceState(
        name: "main", rootPath: repo.root, activeTab: 0,
        tabs: [.harness(cwd: repo.root, conversationId: UUID())])
    ])
    defer { wc.finalizeHarnessForTermination() }

    let tab = wc.current.tabs[0]
    let docA = try wc.faces(of: tab.group).editor.open(repo.url("a.txt"), as: .pinned)
    let docB = try wc.faces(of: tab.group).editor.open(repo.url("b.txt"), as: .pinned)
    edit(docA, "CLOSED-")
    edit(docB, "KEEP-")

    wc.closeTab(tab, origin: .gesture)
    let sheet = try XCTUnwrap(wc.window.attachedSheet)
    wc.faces(of: tab.group).editor.close(docA)
    let docC = try wc.faces(of: tab.group).editor.open(repo.url("c.txt"), as: .pinned)
    edit(docC, "NEW-")

    wc.window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
    XCTAssertEqual(
      try String(contentsOf: repo.url("a.txt"), encoding: .utf8), "one\n",
      "待機中に閉じた文書 A は保存されない")
    XCTAssertEqual(
      try String(contentsOf: repo.url("b.txt"), encoding: .utf8), "KEEP-orig-b\n",
      "提示済みかつ残存する文書 B のみ保存される")
    XCTAssertEqual(
      try String(contentsOf: repo.url("c.txt"), encoding: .utf8), "orig-c\n",
      "未提示の新規未保存文書 C は巻き込んで保存されない")
    let reconfirm = try XCTUnwrap(wc.window.attachedSheet, "未提示文書 C の再確認シートが出る")
    wc.window.endSheet(reconfirm, returnCode: .alertSecondButtonReturn)
    XCTAssertTrue(wc.current.tabs.isEmpty)
  }
}
