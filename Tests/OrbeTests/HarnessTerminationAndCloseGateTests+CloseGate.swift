import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `.gesture` によるタブ閉鎖・workspace 削除の確認再評価ループ（多重シート抑止・キャンセル/保存失敗解放・
/// 兄弟タブ消滅・アイドル化・`removalBlocker`・`rootPath` 空文字正規化・既知タイトル限定 `closed_title`）を守る。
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
              id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
              model: "fake-small", agentSessionId: "a1", startSeq: 0,
              newEntries: [.message(text: "hi")])
          ])))
  }

  /// 未保存＋稼働中ハーネスの 2 段シート、多重起動抑止、キャンセル・保存失敗後の解放、「保存しない」後の無限ループ防止、
  /// および休眠タブ閉鎖時の `closed_title == nil` を守る。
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

    // 休眠・explicitTitle なしの閉鎖は closed_title = NULL（cwd 派生名で本来の title を潰さない）。
    let dormantTab = wc.workspaces[1].tabs[0]
    wc.closeTab(dormantTab, origin: .gesture)
    XCTAssertNil(wc.window.attachedSheet, "休眠タブは確認不要")
    let dormantSaved = try wc.harnessConversationStore.loadConversation(id: dormantId.uuidString)
    XCTAssertEqual(dormantSaved.title, "本来の会話名")
    XCTAssertNil(dormantSaved.closure?.title)

    let busyTab = wc.workspaces[0].tabs[0]
    _ = try attachBusyHub(to: busyTab, in: wc, workspace: wc.workspaces[0], permissionTitle: "t1")
    let doc = try busyTab.group.editor.open(repo.url("a.txt"), as: .pinned)
    edit(doc)

    // 1 枚目: 未保存シート。多重閉鎖（タブ・WS）は抑止される。
    wc.closeTab(busyTab, origin: .gesture)
    let sheet1 = try XCTUnwrap(wc.window.attachedSheet)
    wc.closeTab(busyTab, origin: .gesture)
    wc.closeWorkspace(0, origin: .gesture)
    XCTAssertTrue(wc.window.attachedSheet === sheet1, "多重シートを起動しない")

    // キャンセルで isConfirmingClose が解放され再閉鎖できる。
    wc.window.endSheet(sheet1, returnCode: .alertThirdButtonReturn)
    XCTAssertNil(wc.window.attachedSheet)
    XCTAssertFalse(wc.isConfirmingClose)

    // 外部変更による保存失敗でも isConfirmingClose が解放される。
    try repo.write("a.txt", "outside\n")
    wc.closeTab(busyTab, origin: .gesture)
    let sheetSaveFail = try XCTUnwrap(wc.window.attachedSheet)
    wc.window.endSheet(sheetSaveFail, returnCode: .alertFirstButtonReturn)
    XCTAssertFalse(wc.isConfirmingClose)

    // 「保存しない」→ 2 枚目ハーネス稼働確認 → 確定で無限ループせず閉じる。
    wc.closeTab(busyTab, origin: .gesture)
    wc.window.endSheet(
      try XCTUnwrap(wc.window.attachedSheet), returnCode: .alertSecondButtonReturn)
    let harnessSheet = try XCTUnwrap(wc.window.attachedSheet, "2 枚目のハーネス確認が出る")
    wc.window.endSheet(harnessSheet, returnCode: .alertFirstButtonReturn)
    XCTAssertNil(wc.window.attachedSheet)
    XCTAssertTrue(wc.workspaces[0].tabs.isEmpty)
  }

  /// ハーネス確認待ち中の兄弟タブ消滅で未保存シートへ再評価され、未保存待ち中のアイドル化では 2 枚目を省く。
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

    // 兄弟タブありでハーネス確認を先に出し、待機中に兄弟タブを除去 → 応答後に未保存シートが出る。
    let tab1 = wc.workspaces[0].tabs[0]
    let sibling = wc.workspaces[0].tabs[1]
    _ = try attachBusyHub(to: tab1, in: wc, workspace: wc.workspaces[0], permissionTitle: "sib")
    edit(try tab1.group.editor.open(repo.url("a.txt"), as: .pinned))

    wc.closeTab(tab1, origin: .gesture)
    let busySheet = try XCTUnwrap(wc.window.attachedSheet)
    wc.closeTab(sibling, origin: .controlAPI)
    wc.window.endSheet(busySheet, returnCode: .alertFirstButtonReturn)
    let unsavedSheet = try XCTUnwrap(
      wc.window.attachedSheet, "兄弟タブ消滅で未保存文書が露出し再確認が出る")
    wc.window.endSheet(unsavedSheet, returnCode: .alertSecondButtonReturn)
    XCTAssertTrue(wc.workspaces[0].tabs.isEmpty)

    // 未保存シート待機中にハーネスがアイドル化すれば 2 枚目の稼働確認を出さずに閉じる。
    let tab2 = wc.workspaces[1].tabs[0]
    let (hub2, inq2) = try attachBusyHub(
      to: tab2, in: wc, workspace: wc.workspaces[1], permissionTitle: "idle")
    edit(try tab2.group.editor.open(repo.url("a.txt"), as: .pinned))

    wc.closeTab(tab2, origin: .gesture)
    let firstSheet = try XCTUnwrap(wc.window.attachedSheet)
    try hub2.answer(inquiryId: inq2.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: hub2, atLeast: 1)
    wc.window.endSheet(firstSheet, returnCode: .alertSecondButtonReturn)
    XCTAssertNil(wc.window.attachedSheet, "アイドル化済みなので 2 枚目は出ない")
    XCTAssertTrue(wc.workspaces[1].tabs.isEmpty)
  }

  /// workspace 削除（`.gesture`）が `removalBlocker` 再評価・空 `rootPath` の `nil` 正規化を満たす。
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

    // ws2 削除の確認待ち中に ws1 が消えて最後の通常 WS になると中止されフラグ解放。
    let ws2Idx = try XCTUnwrap(wc.workspaces.firstIndex { $0 === ws2 })
    wc.closeWorkspace(ws2Idx, origin: .gesture)
    let ws2Sheet = try XCTUnwrap(wc.window.attachedSheet)
    let ws1Idx = try XCTUnwrap(wc.workspaces.firstIndex { $0 === ws1 })
    wc.closeWorkspace(ws1Idx, origin: .controlAPI)
    // ws1 の rootPath == "" が nil へ正規化され、closure が無言失敗せず記録される。
    let saved1 = try wc.harnessConversationStore.loadConversation(id: id1.uuidString)
    XCTAssertEqual(saved1.closure?.origin, .controlAPI, "空 rootPath でも閉鎖記録が残る")

    wc.window.endSheet(ws2Sheet, returnCode: .alertFirstButtonReturn)
    XCTAssertFalse(wc.isConfirmingClose)
    XCTAssertTrue(wc.workspaces.contains { $0 === ws2 }, "最後の通常 WS になったら削除を中止する")
  }

  /// 1 枚目で「保存しない」にした文書 A は、2 枚目中に汚れた文書 B の「保存」で保存されない。
  func testGestureCloseTabDoesNotSavePreviouslyDiscardedDocumentWhenSecondBecomesDirty() throws {
    try repo.write("b.txt", "orig-b\n")
    let wc = try restoreWorkspaces([
      WorkspaceState(
        name: "main", rootPath: repo.root, activeTab: 0,
        tabs: [.harness(cwd: repo.root, conversationId: UUID())])
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let tab = wc.current.tabs[0]
    _ = try attachBusyHub(to: tab, in: wc, workspace: wc.current, permissionTitle: "bug1")
    let docA = try tab.group.editor.open(repo.url("a.txt"), as: .pinned)
    edit(docA, "DISCARD-")

    wc.closeTab(tab, origin: .gesture)
    // 文書 A は「保存しない」。
    wc.window.endSheet(
      try XCTUnwrap(wc.window.attachedSheet), returnCode: .alertSecondButtonReturn)
    let busySheet = try XCTUnwrap(wc.window.attachedSheet)
    // 2 枚目シート中に文書 B が汚れる。
    let docB = try tab.group.editor.open(repo.url("b.txt"), as: .pinned)
    edit(docB, "SAVE-")
    wc.window.endSheet(busySheet, returnCode: .alertFirstButtonReturn)

    // 再確認シートで「保存」。
    let reconfirm = try XCTUnwrap(wc.window.attachedSheet)
    wc.window.endSheet(reconfirm, returnCode: .alertFirstButtonReturn)

    let onDiskA = try String(contentsOf: repo.url("a.txt"), encoding: .utf8)
    let onDiskB = try String(contentsOf: repo.url("b.txt"), encoding: .utf8)
    XCTAssertEqual(onDiskA, "one\n", "「保存しない」を選んだ文書 A は上書き保存されない")
    XCTAssertEqual(onDiskB, "SAVE-orig-b\n", "再確認で「保存」した文書 B は保存される")
    XCTAssertTrue(wc.current.tabs.isEmpty, "再確認完了後にタブが閉じる")
  }

  /// 1 枚目で「保存」した文書 A が 2 枚目シート中に再編集されたら、再確認シートを出す。
  func testGestureCloseTabReconfirmsDocumentReeditedAfterSaveDuringHarnessPrompt() throws {
    let wc = try restoreWorkspaces([
      WorkspaceState(
        name: "main", rootPath: repo.root, activeTab: 0,
        tabs: [.harness(cwd: repo.root, conversationId: UUID())])
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let tab = wc.current.tabs[0]
    _ = try attachBusyHub(to: tab, in: wc, workspace: wc.current, permissionTitle: "bug2")
    let docA = try tab.group.editor.open(repo.url("a.txt"), as: .pinned)
    edit(docA, "FIRST-")

    wc.closeTab(tab, origin: .gesture)
    // 1 枚目で「保存」。
    wc.window.endSheet(try XCTUnwrap(wc.window.attachedSheet), returnCode: .alertFirstButtonReturn)
    XCTAssertFalse(docA.isDirty, "前提: 1 枚目で保存済み")
    let busySheet = try XCTUnwrap(wc.window.attachedSheet)
    // 2 枚目シート中に同じ文書 A を再編集。
    edit(docA, "SECOND-")
    XCTAssertTrue(docA.isDirty)
    wc.window.endSheet(busySheet, returnCode: .alertFirstButtonReturn)

    XCTAssertNotNil(wc.window.attachedSheet, "保存後の再編集には未保存確認シートが出る")
  }

  /// 1 枚目で「保存しない」にした文書 A が 2 枚目シート中に追加編集されたら、再確認シートを出す。
  func testGestureCloseTabReconfirmsDocumentEditedAfterDiscardDuringHarnessPrompt() throws {
    let wc = try restoreWorkspaces([
      WorkspaceState(
        name: "main", rootPath: repo.root, activeTab: 0,
        tabs: [.harness(cwd: repo.root, conversationId: UUID())])
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let tab = wc.current.tabs[0]
    _ = try attachBusyHub(to: tab, in: wc, workspace: wc.current, permissionTitle: "discard-edit")
    let docA = try tab.group.editor.open(repo.url("a.txt"), as: .pinned)
    edit(docA, "FIRST-")

    wc.closeTab(tab, origin: .gesture)
    // 1 枚目で「保存しない」。
    wc.window.endSheet(try XCTUnwrap(wc.window.attachedSheet), returnCode: .alertSecondButtonReturn)
    let busySheet = try XCTUnwrap(wc.window.attachedSheet)
    // 2 枚目シート中に同じ文書 A を追加編集（version 増加）。
    edit(docA, "MORE-")
    wc.window.endSheet(busySheet, returnCode: .alertFirstButtonReturn)

    let reconfirm = try XCTUnwrap(wc.window.attachedSheet, "破棄後の追加編集には未保存確認シートが出る")
    wc.window.endSheet(reconfirm, returnCode: .alertSecondButtonReturn)
    XCTAssertTrue(wc.current.tabs.isEmpty)
  }

  /// 未保存確認シートの「保存」前にタブ消滅・WS 削除不能化・終了確定が起きた場合、保存せず解放する。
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

    // 1. タブ先行消滅後の「保存」はディスクを書かず解放する。
    let tab1 = wc.workspaces[0].tabs[0]
    edit(try tab1.group.editor.open(repo.url("a.txt"), as: .pinned), "GONE-")
    wc.closeTab(tab1, origin: .gesture)
    let goneSheet = try XCTUnwrap(wc.window.attachedSheet)
    wc.closeTab(tab1, origin: .controlAPI)
    wc.window.endSheet(goneSheet, returnCode: .alertFirstButtonReturn)
    XCTAssertFalse(wc.isConfirmingClose)
    XCTAssertEqual(try String(contentsOf: repo.url("a.txt"), encoding: .utf8), "one\n")

    // 2. 最後の通常 WS 化（removalBlocker 発生）後の「保存」はディスクを書かず解放する。
    let ws2 = wc.workspaces[1]
    edit(try ws2.tabs[0].group.editor.open(repo.url("b.txt"), as: .pinned), "BLOCKED-")
    wc.closeWorkspace(1, origin: .gesture)
    let wsSheet = try XCTUnwrap(wc.window.attachedSheet)
    wc.closeWorkspace(0, origin: .controlAPI)
    wc.window.endSheet(wsSheet, returnCode: .alertFirstButtonReturn)
    XCTAssertFalse(wc.isConfirmingClose)
    XCTAssertTrue(wc.workspaces.contains { $0 === ws2 })
    XCTAssertEqual(try String(contentsOf: repo.url("b.txt"), encoding: .utf8), "orig-b\n")

    // 3. 終了確定後の「保存」はディスクを書かずタブを残し解放する。
    let tab2 = ws2.tabs[0]
    edit(try tab2.group.editor.open(repo.url("c.txt"), as: .pinned), "TERM-")
    wc.closeTab(tab2, origin: .gesture)
    let termSheet = try XCTUnwrap(wc.window.attachedSheet)
    wc.beginTerminationGuard()
    wc.window.endSheet(termSheet, returnCode: .alertFirstButtonReturn)
    XCTAssertFalse(wc.isConfirmingClose)
    XCTAssertEqual(ws2.tabs.count, 1)
    XCTAssertEqual(try String(contentsOf: repo.url("c.txt"), encoding: .utf8), "orig-c\n")
  }

  /// 未保存確認シートの「保存」は、提示文書のうち現在も対象に属する未保存文書（積集合）のみ保存する。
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
    let docA = try tab.group.editor.open(repo.url("a.txt"), as: .pinned)
    let docB = try tab.group.editor.open(repo.url("b.txt"), as: .pinned)
    edit(docA, "CLOSED-")
    edit(docB, "KEEP-")

    wc.closeTab(tab, origin: .gesture)
    let sheet = try XCTUnwrap(wc.window.attachedSheet)
    // 待機中に docA を閉じて対象から外し、未提示の docC を新規に汚す。
    tab.group.editor.close(docA)
    let docC = try tab.group.editor.open(repo.url("c.txt"), as: .pinned)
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
