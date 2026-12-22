import AppKit
import OrbeEditorCore
import XCTest

@testable import Orbe

/// 保存されていない Stash を失う操作（人によるタブ閉鎖・workspace 削除と、アプリ終了）の確認と、閉鎖の前に、
/// 書いている途中の文を保存することを守る。
///
/// 壊れると何が起きるか: 未発言の会話の Stash が、閉じる・終了する操作で警告なしに失われる。書いている途中の文が、
/// 制御 API による閉鎖で会話 DB に残らない。ほかのタブが閉じただけで編集が終わる。閉じた会話の控えが残り、
/// 以後の終了のたびに、存在しない Stash の確認が出る。
extension HarnessTerminationAndCloseGateTests {
  private func openDraft(in wc: WindowController) throws -> WorkspaceTab {
    let opened = try XCTUnwrap(
      wc.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: nil))
    return try XCTUnwrap(wc.controlResolveTab(opened.tabId))
  }

  /// 発言済みの（会話 DB にレコードがある）会話のタブを開く。
  private func openSpoken(in wc: WindowController) throws -> WorkspaceTab {
    let tab = try openDraft(in: wc)
    let (hub, inquiry) = try attachBusyHub(to: tab, in: wc, workspace: wc.current)
    try hub.answer(inquiryId: inquiry.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: hub, atLeast: 1)
    return tab
  }

  /// `tab` の Stash ポップオーバーを開き、`row` の編集欄に `text` を書いた状態にする。
  @discardableResult
  private func write(
    _ text: String, in row: HarnessStashPopoverModel.Row, of tab: WorkspaceTab,
    in wc: WindowController
  ) throws -> HarnessStashPopoverModel {
    wc.showHarnessStashPopover(for: tab)
    let popover = try XCTUnwrap(wc.model.harnessStashPopover)
    popover.beginEditing(row)
    popover.editedText = text
    return popover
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
    XCTAssertNotNil(
      wc.window.attachedSheet,
      "未保存の Stash があれば確認が出る。testCloseDoesNotAskAboutSavedStashOrControlAPIClose の対で、"
        + "これが待たずに成り立たなくなったら、そのテストが確かめる時点も成り立たない")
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
    let saved = try openSpoken(in: wc)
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

  /// workspace 削除と終了は、全タブの未保存の Stash を稼働中の作業より先に確認する。終了は、書いている途中の文も
  /// 数える（人の操作による閉鎖での数え方は `testGestureCloseCountsStashBeingWritten`）。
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
    try write("二", in: .add, of: draft, in: wc)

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

  /// 制御 API によるタブ閉鎖・workspace 削除は、発言済みの会話で追加中・編集中の文を会話 DB に保存してから閉じる。
  func testControlAPICloseSavesStashBeingWritten() throws {
    struct Case {
      let name: String
      let row: HarnessStashPopoverModel.Row
      let close: (WindowController, WorkspaceTab) throws -> Void
      let expected: [String]
    }
    let closeTab = { (wc: WindowController, tab: WorkspaceTab) in
      wc.closeTab(tab, origin: .controlAPI)
    }
    let closeWorkspace = { (wc: WindowController, tab: WorkspaceTab) in
      wc.closeWorkspace(try XCTUnwrap(wc.store.workspaceIndex(of: tab)), origin: .controlAPI)
    }
    let cases = [
      Case(name: "タブ・追加中", row: .add, close: closeTab, expected: ["書いている途中", "既存"]),
      Case(name: "タブ・編集中", row: .item(seq: 1), close: closeTab, expected: ["書いている途中"]),
      Case(
        name: "workspace・追加中", row: .add, close: closeWorkspace, expected: ["書いている途中", "既存"]),
      Case(
        name: "workspace・編集中", row: .item(seq: 1), close: closeWorkspace, expected: ["書いている途中"]),
    ]
    for testCase in cases {
      let wc = try restoreWorkspaces([
        WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: []),
        WorkspaceState(name: "other", rootPath: repo.root, activeTab: 0, tabs: []),
      ])
      defer {
        Support.shutdownAll(wc.harnessHubRegistry)
        wc.finalizeHarnessForTermination()
      }
      let tab = try openSpoken(in: wc)
      let body = try XCTUnwrap(tab.harnessBody)
      body.stash.add("既存")
      try write("書いている途中", in: testCase.row, of: tab, in: wc)

      try testCase.close(wc, tab)
      XCTAssertNil(wc.store.workspaceIndex(of: tab), testCase.name)
      XCTAssertNil(
        wc.model.harnessStashPopover,
        "\(testCase.name): 会話を閉じると編集も終わる。testClosingOtherTabsAndWorkspacesKeepsStashEditing の対で、"
          + "これが待たずに成り立たなくなったら、そのテストが確かめる時点も成り立たない")
      XCTAssertEqual(
        try wc.harnessConversationStore.loadStash(conversationId: body.conversationId.uuidString)
          .map(\.text),
        testCase.expected, testCase.name)
    }
  }

  /// 人の操作による閉鎖は、書いている途中の文だけがある未発言の会話でも、その文を数えて確認する。
  func testGestureCloseCountsStashBeingWritten() throws {
    for closesWorkspace in [false, true] {
      let name = closesWorkspace ? "workspace" : "タブ"
      let wc = try restoreWorkspaces([
        WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: []),
        WorkspaceState(name: "other", rootPath: repo.root, activeTab: 0, tabs: []),
      ])
      defer {
        Support.shutdownAll(wc.harnessHubRegistry)
        wc.finalizeHarnessForTermination()
      }
      let tab = try openDraft(in: wc)
      try write("書いている途中", in: .add, of: tab, in: wc)

      if closesWorkspace {
        wc.closeWorkspace(try XCTUnwrap(wc.store.workspaceIndex(of: tab)), origin: .gesture)
      } else {
        wc.closeTab(tab, origin: .gesture)
      }
      XCTAssertNotNil(wc.window.attachedSheet, name)
      try respond(.alertSecondButtonReturn, in: wc)
      XCTAssertNotNil(wc.store.workspaceIndex(of: tab), name)
      XCTAssertEqual(tab.harnessBody?.stash.items.map(\.text), ["書いている途中"], name)
    }
  }

  /// 編集している会話とは別のタブ・workspace を閉じても、開いている編集は続く。
  func testClosingOtherTabsAndWorkspacesKeepsStashEditing() throws {
    let wc = try restoreWorkspaces([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: []),
      WorkspaceState(
        name: "other", rootPath: repo.root, activeTab: 0,
        tabs: [.harness(cwd: repo.root, conversationId: UUID())]),
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let main = wc.current
    let other = try XCTUnwrap(wc.workspaces.first { $0.name == "other" })
    let controlled = try openDraft(in: wc)
    let gestured = try openDraft(in: wc)
    let edited = try openDraft(in: wc)
    let popover = try write("書いている途中", in: .add, of: edited, in: wc)

    wc.closeTab(controlled, origin: .controlAPI)
    wc.closeTab(gestured, origin: .gesture)
    wc.closeWorkspace(
      try XCTUnwrap(wc.workspaces.firstIndex { $0 === other }), origin: .controlAPI)
    XCTAssertEqual(main.tabs.map(\.id), [edited.id], "前提: ほかのタブは閉じた")
    XCTAssertFalse(wc.workspaces.contains { $0 === other }, "前提: ほかの workspace は消えた")

    XCTAssertEqual(wc.model.overlay, .harnessStashPopover)
    XCTAssertTrue(wc.model.harnessStashPopover === popover)
    XCTAssertEqual(popover.editedRow, .add)
    XCTAssertEqual(popover.editedText, "書いている途中")
    XCTAssertEqual(edited.harnessBody?.stash.items, [])
  }
}
