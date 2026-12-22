import AppKit
import OrbeEditorCore
import XCTest

@testable import Orbe

/// 保存されていない Stash を失う操作（人によるタブ閉鎖・workspace 削除と、アプリ終了）の確認を守る。
///
/// 壊れると何が起きるか: 未発言の会話の Stash が、閉じる・終了する操作で警告なしに失われる。閉じた会話の控えが残り、
/// 以後の終了のたびに、存在しない Stash の確認が出る。
extension HarnessTerminationAndCloseGateTests {
  private func openDraft(in wc: WindowController) throws -> WorkspaceTab {
    let opened = try XCTUnwrap(
      wc.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: nil))
    return try XCTUnwrap(wc.controlResolveTab(opened.tabId))
  }

  private func respond(_ response: NSApplication.ModalResponse, in wc: WindowController) throws {
    wc.window.endSheet(try XCTUnwrap(wc.window.attachedSheet), returnCode: response)
  }

  /// タブ閉鎖は「未保存の文書 → 未保存の Stash」の順に確認し、キャンセルでタブと Stash を保つ。破棄して閉じると
  /// 控えも消える。
  func testGestureCloseTabConfirmsUnsavedStashAfterDocuments() throws {
    let wc = try restoreWorkspaces([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let tab = try openDraft(in: wc)
    let stash = try XCTUnwrap(tab.harnessBody).stash
    stash.add("控え")
    edit(try tab.group.editor.open(repo.url("a.txt"), as: .pinned))

    wc.closeTab(tab, origin: .gesture)
    try respond(.alertSecondButtonReturn, in: wc)  // 文書は保存しない
    try respond(.alertSecondButtonReturn, in: wc)  // Stash の確認をキャンセル
    XCTAssertFalse(wc.isConfirmingClose)
    XCTAssertEqual(wc.current.tabs.count, 1, "キャンセルでタブが残る")
    XCTAssertEqual(stash.items.map(\.text), ["控え"])

    wc.closeTab(tab, origin: .gesture)
    try respond(.alertSecondButtonReturn, in: wc)
    try respond(.alertFirstButtonReturn, in: wc)
    XCTAssertTrue(wc.current.tabs.isEmpty)
    XCTAssertEqual(wc.harnessConversationStore.unsavedStashCount, 0, "閉じた会話の控えは残さない")
  }

  /// Stash を会話とともに保存できているタブの閉鎖と、制御 API による閉鎖は、確認を出さずに閉じる
  /// （確認が出る場合は `testGestureCloseTabConfirmsUnsavedStashAfterDocuments`）。
  func testCloseDoesNotAskAboutSavedStashOrControlAPIClose() throws {
    let wc = try restoreWorkspaces([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let saved = try openDraft(in: wc)
    let (hub, inquiry) = try attachBusyHub(to: saved, in: wc, workspace: wc.current)
    try hub.answer(inquiryId: inquiry.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: hub, atLeast: 1)
    try XCTUnwrap(saved.harnessBody).stash.add("保存済み")
    wc.closeTab(saved, origin: .gesture)
    XCTAssertNil(wc.window.attachedSheet)
    XCTAssertTrue(wc.current.tabs.isEmpty)

    let controlled = try openDraft(in: wc)
    try XCTUnwrap(controlled.harnessBody).stash.add("控え")
    wc.closeTab(controlled, origin: .controlAPI)
    XCTAssertNil(wc.window.attachedSheet)
    XCTAssertTrue(wc.current.tabs.isEmpty)
    XCTAssertEqual(wc.harnessConversationStore.unsavedStashCount, 0)
  }

  /// workspace 削除と終了は、全タブの未保存の Stash を稼働中の作業より先に確認し、開いた編集欄で書いている文も数える。
  func testWorkspaceRemovalAndQuitConfirmUnsavedStashBeforeBusyWork() throws {
    let wc = try restoreWorkspaces([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: []),
      WorkspaceState(name: "other", rootPath: repo.root, activeTab: 0, tabs: []),
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let workspace = wc.current
    let busy = try openDraft(in: wc)
    let (hub, _) = try attachBusyHub(to: busy, in: wc, workspace: workspace)
    let draft = try openDraft(in: wc)
    let stash = try XCTUnwrap(draft.harnessBody).stash
    stash.add("一")
    wc.showHarnessStashPopover(for: draft)
    let popover = try XCTUnwrap(wc.model.harnessStashPopover)
    popover.beginEditing(.add)
    popover.editedText = "二"

    let delegate = AppDelegate()
    var asked: [String] = []
    delegate.hasTerminalProcessForQuit = { false }
    delegate.confirmUnsavedStash = { count, _ in
      asked.append("stash \(count)")
      return asked.count > 1
    }
    delegate.confirmBusy = { _, _ in
      asked.append("busy")
      return false
    }
    XCTAssertEqual(delegate.handleShouldTerminate(windowController: wc), .terminateCancel)
    XCTAssertEqual(asked, ["stash 2"], "キャンセルなら次の確認へ進まない")
    XCTAssertEqual(delegate.handleShouldTerminate(windowController: wc), .terminateCancel)
    XCTAssertEqual(asked, ["stash 2", "stash 2", "busy"])
    XCTAssertEqual(stash.items.map(\.text), ["二", "一"])

    wc.closeWorkspace(0, origin: .gesture)
    try respond(.alertFirstButtonReturn, in: wc)
    XCTAssertFalse(hub.isClosing, "稼働中の確認が残っている")
    try respond(.alertFirstButtonReturn, in: wc)
    XCTAssertFalse(wc.workspaces.contains { $0 === workspace })
    XCTAssertEqual(wc.harnessConversationStore.unsavedStashCount, 0)
  }
}
