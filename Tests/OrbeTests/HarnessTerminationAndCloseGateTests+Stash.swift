import AppKit
import OrbeEditorCore
import XCTest

@testable import Orbe

extension HarnessTerminationAndCloseGateTests {
  private func openDraft(in wc: WindowController) throws -> WorkspaceTab {
    let opened = try XCTUnwrap(
      wc.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: nil))
    return try XCTUnwrap(wc.controlResolveTab(opened.tabId))
  }

  private func openSpoken(in wc: WindowController) throws -> WorkspaceTab {
    let tab = try openDraft(in: wc)
    let (hub, inquiry) = try attachBusyHub(to: tab, in: wc, workspace: wc.current)
    try hub.answer(inquiryId: inquiry.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: hub, atLeast: 1)
    return tab
  }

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

  func testGestureCloseDiscardsDraftsAfterDocumentConfirmation() throws {
    let wc = try restoreWorkspaces([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])
    ])
    defer { wc.finalizeHarnessForTermination() }
    let tab = try openDraft(in: wc)
    let body = try XCTUnwrap(tab.harnessBody)
    let composer = try XCTUnwrap(body.hostView.streamModel?.composer)
    body.stash.add("控え")
    composer.updateDraftFromUser("本文")
    edit(try tab.group.editor.open(repo.url("a.txt"), as: .pinned))

    wc.closeTab(tab, origin: .gesture)
    wc.window.endSheet(try XCTUnwrap(wc.window.attachedSheet), returnCode: .alertThirdButtonReturn)
    XCTAssertFalse(wc.isConfirmingClose)
    XCTAssertEqual(wc.current.tabs.count, 1)
    let store = wc.harnessConversationStore
    XCTAssertEqual(try store.loadStash(scope: body.storageScope), body.stash.items)
    XCTAssertEqual(try store.loadComposerDraft(scope: body.storageScope), "本文")

    wc.closeTab(tab, origin: .gesture)
    wc.window.endSheet(try XCTUnwrap(wc.window.attachedSheet), returnCode: .alertSecondButtonReturn)
    XCTAssertTrue(wc.current.tabs.isEmpty)
    XCTAssertEqual(try store.loadStash(scope: body.storageScope), [])
    XCTAssertNil(try store.loadComposerDraft(scope: body.storageScope))
  }

  func testGestureCloseKeepsSpokenDraftsAndControlCloseDiscardsUnstartedDrafts() throws {
    let wc = try restoreWorkspaces([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let store = wc.harnessConversationStore
    let saved = try openSpoken(in: wc)
    let body = try XCTUnwrap(saved.harnessBody)
    body.stash.add("保存済み")
    let composer = try XCTUnwrap(body.hostView.streamModel?.composer)
    composer.setComposing(true)
    composer.updateDraftFromUser("変換中")
    wc.closeTab(saved, origin: .gesture)
    XCTAssertTrue(wc.current.tabs.isEmpty)
    XCTAssertEqual(try store.loadStash(scope: body.storageScope), body.stash.items)
    XCTAssertEqual(try store.database?.loadComposerDraft(scope: body.storageScope), "変換中")

    let controlled = try openDraft(in: wc)
    let draft = try XCTUnwrap(controlled.harnessBody)
    draft.stash.add("控え")
    wc.closeTab(controlled, origin: .controlAPI)
    XCTAssertTrue(wc.current.tabs.isEmpty)
    XCTAssertEqual(try store.loadStash(scope: draft.storageScope), [])
  }

  func testCancellingQuitKeepsEditingUntilWorkspaceRemovalIsConfirmed() throws {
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
    _ = try attachBusyHub(to: busy, in: wc, workspace: workspace)
    let draft = try openDraft(in: wc)
    let body = try XCTUnwrap(draft.harnessBody)
    body.stash.add("一")
    let popover = try write("二", in: .add, of: draft, in: wc)

    let delegate = AppDelegate()
    delegate.hasTerminalProcessForQuit = { false }
    delegate.confirmBusy = { kinds, _ in
      XCTAssertEqual(kinds, [.harness])
      return false
    }
    XCTAssertEqual(delegate.handleShouldTerminate(windowController: wc), .terminateCancel)
    XCTAssertEqual(popover.editedRow, .add)
    XCTAssertEqual(popover.editedText, "二")
    XCTAssertEqual(body.stash.items.map(\.text), ["一"])

    wc.closeWorkspace(0, origin: .gesture)
    wc.window.endSheet(try XCTUnwrap(wc.window.attachedSheet), returnCode: .alertFirstButtonReturn)
    XCTAssertFalse(wc.workspaces.contains { $0 === workspace })
    XCTAssertEqual(try wc.harnessConversationStore.loadStash(scope: body.storageScope), [])
  }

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
        try wc.harnessConversationStore.loadStash(scope: .conversation(body.conversationId))
          .map(\.text),
        testCase.expected, testCase.name)
    }
  }

  func testTerminationPersistsStashEditingAndMarkedTextInUnstartedTab() throws {
    let wc = try restoreWorkspaces([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])
    ])
    let tab = try openDraft(in: wc)
    let body = try XCTUnwrap(tab.harnessBody)
    let composer = try XCTUnwrap(body.hostView.streamModel?.composer)
    composer.setComposing(true)
    composer.updateDraftFromUser("変換中")
    try write("編集中", in: .add, of: tab, in: wc)
    wc.finalizeHarnessForTermination()

    let store = HarnessConversationStore.open(holding: [body.conversationId.uuidString])
    defer { store.close() }
    XCTAssertEqual(try store.loadStash(scope: body.storageScope).map(\.text), ["編集中"])
    XCTAssertEqual(try store.loadComposerDraft(scope: body.storageScope), "変換中")
  }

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
