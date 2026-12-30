import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessTerminationAndCloseGateTests {
  private func openDraft(
    in wc: WindowController, firstInput: String? = nil
  ) throws -> WorkspaceTab {
    let opened = try XCTUnwrap(
      wc.session.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: firstInput))
    return try XCTUnwrap(wc.session.controlResolveTab(opened.tabId))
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
    defer { wc.session.finalizeHarnessForTermination() }
    let tab = try openDraft(in: wc)
    let body = try XCTUnwrap(tab.harnessBody)
    let composer = try XCTUnwrap(wc.harnessHost(of: body)?.streamModel?.composer)
    let store = wc.harnessConversationStore
    let scope = HarnessConversationScope.conversation(body.conversationId)
    body.stash.add("控え")
    composer.updateDraftFromUser("保存済み")
    store.flushPendingComposerDrafts()
    composer.updateDraftFromUser("本文")
    edit(try wc.faces(of: tab.group).editor.open(repo.url("a.txt"), as: .pinned))

    wc.closeTab(tab)
    wc.window.endSheet(try XCTUnwrap(wc.window.attachedSheet), returnCode: .alertThirdButtonReturn)
    XCTAssertFalse(wc.isConfirmingClose)
    XCTAssertEqual(wc.current.tabs.count, 1)
    XCTAssertEqual(try store.loadStash(scope: scope).map(\.text), ["控え"])
    XCTAssertEqual(try store.loadComposerDraft(scope: scope), "本文")

    wc.closeTab(tab)
    wc.window.endSheet(try XCTUnwrap(wc.window.attachedSheet), returnCode: .alertSecondButtonReturn)
    XCTAssertTrue(wc.current.tabs.isEmpty)
    store.flushPendingComposerDrafts()
    XCTAssertEqual(try store.loadStash(scope: scope), [])
    XCTAssertNil(try store.loadComposerDraft(scope: scope))
  }

  func testCancellingQuitKeepsEditingUntilWorkspaceRemovalIsConfirmed() throws {
    let wc = try restoreWorkspaces([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: []),
      WorkspaceState(name: "other", rootPath: repo.root, activeTab: 0, tabs: []),
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let workspace = wc.current
    let busy = try openDraft(in: wc)
    _ = try attachBusyHub(to: busy, in: wc, workspace: workspace)
    let draft = try openDraft(in: wc)
    let body = try XCTUnwrap(draft.harnessBody)
    body.stash.add("一")
    let popover = try write("二", in: .add, of: draft, in: wc)

    let delegate = AppDelegate.failingOnConfirmation()
    delegate.confirmBusy = { kinds, _ in
      XCTAssertEqual(kinds, [.harness])
      return false
    }
    XCTAssertEqual(delegate.handleShouldTerminate(windowController: wc), .terminateCancel)
    XCTAssertEqual(popover.editedRow, .add)
    XCTAssertEqual(popover.editedText, "二")
    XCTAssertEqual(body.stash.items.map(\.text), ["一"])

    wc.closeWorkspace(0)
    wc.window.endSheet(try XCTUnwrap(wc.window.attachedSheet), returnCode: .alertFirstButtonReturn)
    XCTAssertFalse(wc.workspaces.contains { $0 === workspace })
    let scope = HarnessConversationScope.conversation(body.conversationId)
    XCTAssertEqual(try wc.harnessConversationStore.loadStash(scope: scope), [])
  }

  func testControlAPICloseSavesStashBeingWritten() throws {
    struct Case {
      let name: String
      let row: HarnessStashPopoverModel.Row
      let close: (WindowController, WorkspaceTab) throws -> Void
      let expected: [String]
    }
    let closeTab = { (wc: WindowController, tab: WorkspaceTab) in
      wc.session.closeTab(tab, origin: .controlAPI)
    }
    let closeWorkspace = { (wc: WindowController, tab: WorkspaceTab) in
      wc.session.closeWorkspace(
        try XCTUnwrap(wc.store.workspaceIndex(of: tab)), origin: .controlAPI)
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
        wc.session.finalizeHarnessForTermination()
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

  private func beginComposition(in body: HarnessTabBody, of wc: WindowController) throws {
    let stream = try XCTUnwrap(wc.harnessHost(of: body)?.streamModel)
    pumpMain(until: { stream.focusCoordinator.composerTextView != nil }, "入力欄の表示")
    let textView = try XCTUnwrap(stream.focusCoordinator.composerTextView)
    wc.window.makeFirstResponder(textView)
    textView.insertText("本文", replacementRange: textView.selectedRange())
    textView.setMarkedText(
      "へんかん", selectedRange: NSRange(location: 4, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    flush(wc.window)
    XCTAssertEqual(textView.string, "本文へんかん")
    XCTAssertTrue(textView.hasMarkedText())
    XCTAssertTrue(stream.composer.isComposing)
  }

  func testTerminationIncludesMarkedTextBeforeTextDidChange() throws {
    let wc = try restoreWorkspaces([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])
    ])
    let tab = try openDraft(in: wc)
    let body = try XCTUnwrap(tab.harnessBody)
    try beginComposition(in: body, of: wc)
    wc.session.finalizeHarnessForTermination()

    let store = HarnessConversationStore.open(holding: [body.conversationId.uuidString])
    defer { store.close() }
    let scope = HarnessConversationScope.conversation(body.conversationId)
    XCTAssertEqual(try store.loadComposerDraft(scope: scope), "本文へんかん")
  }

  func testClosingKeepsMarkedTextAndIgnoresInputAfterwards() throws {
    let cases: [(name: String, close: (WindowController, WorkspaceTab) throws -> Void)] = [
      ("タブ", { $0.session.closeTab($1, origin: .controlAPI) }),
      (
        "workspace",
        { wc, tab in
          wc.session.closeWorkspace(
            try XCTUnwrap(wc.store.workspaceIndex(of: tab)), origin: .controlAPI)
        }
      ),
    ]
    for (name, close) in cases {
      let wc = try restoreWorkspaces([
        WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: []),
        WorkspaceState(name: "other", rootPath: repo.root, activeTab: 0, tabs: []),
      ])
      defer {
        Support.shutdownAll(wc.harnessHubRegistry)
        wc.session.finalizeHarnessForTermination()
      }
      let tab = try openSpoken(in: wc)
      let body = try XCTUnwrap(tab.harnessBody)
      let composer = try XCTUnwrap(wc.harnessHost(of: body)?.streamModel?.composer)
      try beginComposition(in: body, of: wc)

      try close(wc, tab)

      XCTAssertNil(wc.store.workspaceIndex(of: tab), name)
      let store = wc.harnessConversationStore
      let database = try store.requireDatabase()
      let scope = HarnessConversationScope.conversation(body.conversationId)
      XCTAssertEqual(try database.loadComposerDraft(scope: scope), "本文へんかん", name)
      composer.updateDraftFromUser("閉じた後の文字")
      store.flushPendingComposerDrafts()
      XCTAssertEqual(try database.loadComposerDraft(scope: scope), "本文へんかん", name)
    }
  }

  func testTerminationPersistsStashEditingAndMarkedTextInUnstartedTab() throws {
    let wc = try restoreWorkspaces([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])
    ])
    let tab = try openDraft(in: wc)
    let body = try XCTUnwrap(tab.harnessBody)
    let composer = try XCTUnwrap(wc.harnessHost(of: body)?.streamModel?.composer)
    composer.setComposing(true)
    composer.updateDraftFromUser("変換中")
    try write("編集中", in: .add, of: tab, in: wc)
    wc.session.finalizeHarnessForTermination()

    let store = HarnessConversationStore.open(holding: [body.conversationId.uuidString])
    defer { store.close() }
    let scope = HarnessConversationScope.conversation(body.conversationId)
    XCTAssertEqual(try store.loadStash(scope: scope).map(\.text), ["編集中"])
    XCTAssertEqual(try store.loadComposerDraft(scope: scope), "変換中")
  }

  func testReleasingTheWindowKeepsMarkedTextInUnstartedTab() throws {
    weak var released: WindowController?
    let conversation = try autoreleasepool {
      let wc = try restoreWorkspaces([
        WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])
      ])
      released = wc
      let body = try XCTUnwrap(try openDraft(in: wc).harnessBody)
      let composer = try XCTUnwrap(wc.harnessHost(of: body)?.streamModel?.composer)
      composer.setComposing(true)
      composer.updateDraftFromUser("変換中")
      return body.conversationId
    }
    nextTurn()
    XCTAssertNil(released, "前提: WindowController が解放された")

    let store = HarnessConversationStore.open(holding: [conversation.uuidString])
    defer { store.close() }
    XCTAssertEqual(try store.loadComposerDraft(scope: .conversation(conversation)), "変換中")
  }

  private func releaseWindow(
    after prepare: (WindowController) throws -> WorkspaceTab
  ) throws -> SessionController {
    weak var window: WindowController?
    weak var screen: HarnessStreamModel?
    let session = try autoreleasepool {
      let wc = try restoreWorkspaces([
        WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])
      ])
      window = wc
      screen = wc.harnessHost(of: try prepare(wc))?.streamModel
      XCTAssertNotNil(screen)
      return wc.session
    }
    pumpMain(until: { window == nil && screen == nil }, "画面の解放")
    return session
  }

  func testUndeliveredInputReturnsToTheComposer() throws {
    let wc = try restoreWorkspaces([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let tab = try openSpoken(in: wc)
    let body = try XCTUnwrap(tab.harnessBody)
    guard case .live(let hub) = body.binding else { return XCTFail("前提: 会話は続いている") }

    hub.notify(
      .recoveredInput([HarnessDelivery(kind: .human, summary: "追加", shown: "追加", text: "追加")]))

    XCTAssertEqual(wc.harnessHost(of: tab)?.streamModel?.composer.draft, "追加")
    XCTAssertEqual(body.stash.items.map(\.text), [])
    XCTAssertEqual(
      try wc.harnessConversationStore.loadComposerDraft(scope: body.storageScope), "追加")
  }

  func testResendingAfterTheWindowIsReleasedClearsOnlyTheUneditedDraft() throws {
    try Support.stageBundledOrbeMcp()
    for edited in [nil, "!say edited"] as [String?] {
      SettingsPersistence.saveGlobal(SettingsLayer())
      let session = try releaseWindow { wc in
        let tab = try openDraft(in: wc, firstInput: "!say later")
        let composer = try XCTUnwrap(wc.harnessHost(of: tab)?.streamModel?.composer)
        XCTAssertEqual(composer.draft, "!say later", "前提: 始められなかった入力は入力欄へ戻る")
        if let edited { composer.updateDraftFromUser(edited) }
        return tab
      }
      defer {
        Support.shutdownAll(session.harnessHubRegistry)
        session.finalizeHarnessForTermination()
      }
      let body = try XCTUnwrap(session.activeTab?.harnessBody)

      session.applySetting(
        SettingChange(
          SettingKeys.harnessAdapterCommandClaude,
          "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude"), scope: .global)

      XCTAssertEqual(body.isConnecting, edited == nil)
      XCTAssertEqual(
        try session.harnessConversationStore.loadComposerDraft(scope: body.storageScope), edited)
    }
  }

  func testInputsReturnToStashAfterTheWindowIsReleased() throws {
    let session = try releaseWindow { wc in
      _ = try openSpoken(in: wc)
      return try openDraft(in: wc)
    }
    defer {
      Support.shutdownAll(session.harnessHubRegistry)
      session.finalizeHarnessForTermination()
    }

    let bodies = session.workspaces[0].tabs.compactMap(\.harnessBody)
    let (spoken, draft) = (try XCTUnwrap(bodies.first), try XCTUnwrap(bodies.last))
    guard case .live(let hub) = spoken.binding else { return XCTFail("前提: 会話は続いている") }
    hub.notify(
      .recoveredInput([HarnessDelivery(kind: .human, summary: "追加", shown: "追加", text: "追加")]))
    draft.failFreshConnectImmediately(
      draft: .init(kind: .claude), environment: .empty, failure: .adapterNotInstalled(.claude),
      pendingFirstInput: .composer("最初の依頼"))

    for (body, text) in [(spoken, "追加"), (draft, "最初の依頼")] {
      XCTAssertEqual(
        try session.harnessConversationStore.loadStash(scope: body.storageScope).map(\.text),
        [text])
    }
    XCTAssertNotNil(draft.failedFirstInput?.stashSeq)
  }

  func testClosingOtherTabsAndWorkspacesKeepsStashEditing() throws {
    let dormant = UUID()
    let scope = HarnessConversationScope.conversation(dormant)
    let store = HarnessConversationStore.open()
    store.saveStash([.init(seq: 1, text: "控え")], scope: scope)
    store.scheduleComposerDraftSave("未発言", scope: scope)
    store.close()
    let wc = try restoreWorkspaces([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: []),
      WorkspaceState(
        name: "other", rootPath: repo.root, activeTab: 0,
        tabs: [.harness(cwd: repo.root, conversationId: dormant)]),
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let main = wc.current
    let other = try XCTUnwrap(wc.workspaces.first { $0.name == "other" })
    let drafts = wc.harnessConversationStore
    XCTAssertTrue(try XCTUnwrap(other.tabs.first?.harnessBody).isDormant)
    XCTAssertEqual(try drafts.loadStash(scope: scope).map(\.text), ["控え"])
    XCTAssertEqual(try drafts.loadComposerDraft(scope: scope), "未発言")
    let controlled = try openDraft(in: wc)
    try XCTUnwrap(controlled.harnessBody).stash.add("制御 API")
    let gestured = try openDraft(in: wc)
    let edited = try openDraft(in: wc)
    let popover = try write("書いている途中", in: .add, of: edited, in: wc)

    wc.session.closeTab(controlled, origin: .controlAPI)
    wc.closeTab(gestured)
    wc.session.closeWorkspace(
      try XCTUnwrap(wc.workspaces.firstIndex { $0 === other }), origin: .controlAPI)
    XCTAssertEqual(main.tabs.map(\.id), [edited.id], "前提: ほかのタブは閉じた")
    XCTAssertFalse(wc.workspaces.contains { $0 === other }, "前提: ほかの workspace は消えた")
    let controlledId = try XCTUnwrap(controlled.harnessBody).conversationId
    XCTAssertEqual(try drafts.loadStash(scope: .conversation(controlledId)), [])
    XCTAssertEqual(try drafts.loadStash(scope: scope), [])
    XCTAssertNil(try drafts.loadComposerDraft(scope: scope))

    XCTAssertEqual(wc.model.overlay, .harnessStashPopover)
    XCTAssertTrue(wc.model.harnessStashPopover === popover)
    XCTAssertEqual(popover.editedRow, .add)
    XCTAssertEqual(popover.editedText, "書いている途中")
    XCTAssertEqual(edited.harnessBody?.stash.items, [])
  }
}
