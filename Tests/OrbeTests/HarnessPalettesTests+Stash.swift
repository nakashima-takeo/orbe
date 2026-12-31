import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessPalettesTests {
  func testControlSSavesWrittenTextOrTogglesPopover() throws {
    let env = try makeLivePaletteWindow("ws-stash-key")
    let (wc, body, stream) = (env.wc, env.body, env.stream)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    env.hub.submitHuman("!say 最初")
    pumpMain(until: { env.hub.isMaterialized && !env.hub.hasRunningTurn }, "会話の行ができる")
    let pressControlS = { self.deliverKeyDown(.key("s", .control), to: env.window) }

    stream.composer.updateDraftFromUser("一")
    let store = wc.harnessConversationStore
    let database = try store.requireDatabase()
    let scope = body.storageScope
    store.flushPendingComposerDrafts()
    XCTAssertEqual(try database.loadComposerDraft(scope: scope), "一")
    pressControlS()
    XCTAssertNil(try database.loadComposerDraft(scope: scope))
    XCTAssertTrue(store.pendingComposerDrafts.isEmpty)
    XCTAssertEqual(body.stash.items.map(\.text), ["一"])
    XCTAssertEqual(stream.composer.draft, "")
    XCTAssertEqual(wc.model.overlay, .none)
    XCTAssertEqual(
      try wc.harnessConversationStore.loadStash(scope: .conversation(body.conversationId)),
      body.stash.items)

    pressControlS()
    XCTAssertEqual(wc.model.overlay, .harnessStashPopover)
    stream.composer.updateDraftFromUser("二")
    pressControlS()
    XCTAssertEqual(wc.model.overlay, .harnessStashPopover, "保存では開閉を変えない")
    XCTAssertEqual(body.stash.items.map(\.text), ["二", "一"])

    let popover = try XCTUnwrap(wc.model.harnessStashPopover)
    popover.beginEditing(.add)
    popover.editedText = "三"
    pressControlS()
    XCTAssertEqual(wc.model.overlay, .harnessStashPopover, "編集中は保存して一覧へ戻る")
    XCTAssertEqual(body.stash.items.map(\.text), ["三", "二", "一"])
    pressControlS()
    XCTAssertEqual(wc.model.overlay, .none)
  }

  func testFailedComposerMovePreservesBothDraftAndStashUntilRetry() throws {
    let env = try makeLivePaletteWindow("ws-stash-rollback")
    let (wc, body, stream) = (env.wc, env.body, env.stream)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let store = wc.harnessConversationStore
    let database = try store.requireDatabase()
    let scope = body.storageScope
    body.stash.add("既存")
    stream.composer.updateDraftFromUser("書きかけ")
    store.flushPendingComposerDrafts()
    for operation in ["INSERT ON stashes", "DELETE ON composer_drafts"] {
      try database.db.exec(
        """
        CREATE TEMP TRIGGER reject_move BEFORE \(operation)
        BEGIN SELECT RAISE(ABORT, '移動失敗'); END;
        """)
      stream.stashComposer()
      try database.db.exec("DROP TRIGGER reject_move")
      store.flushPendingComposerDrafts()

      XCTAssertEqual(try database.loadStash(scope: scope).map(\.text), ["既存"])
      XCTAssertEqual(try database.loadComposerDraft(scope: scope), "書きかけ")
      XCTAssertEqual(body.stash.items.map(\.text), ["既存"])
      XCTAssertEqual(stream.composer.draft, "書きかけ")
    }

    stream.composer.updateDraftFromUser("改稿")
    stream.stashComposer()
    XCTAssertTrue(store.pendingComposerDrafts.isEmpty)
    store.flushPendingComposerDrafts()
    XCTAssertNil(try database.loadComposerDraft(scope: scope))
    XCTAssertEqual(try database.loadStash(scope: scope).map(\.text), ["改稿", "既存"])
  }

  func testControlSLeavesCompositionAloneAndIgnoresRepeat() throws {
    let env = try makeLivePaletteWindow("ws-stash-ime")
    let (wc, window, body, stream) = (env.wc, env.window, env.body, env.stream)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let press = { (isRepeat: Bool) in
      self.deliverKeyDown(.key("s", .control, isRepeat: isRepeat), to: window)
    }
    let composer = try mountedComposer(of: stream)
    let store = wc.harnessConversationStore
    let scope = HarnessConversationScope.conversation(body.conversationId)
    window.makeFirstResponder(composer)
    composer.setMarkedText(
      "へんかん", selectedRange: NSRange(location: 4, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    composer.didChangeText()
    XCTAssertEqual(stream.composer.draft, "へんかん")
    press(false)
    XCTAssertEqual(body.stash.items, [], "変換中は保存しない")
    XCTAssertNil(try store.loadComposerDraft(scope: scope))
    XCTAssertEqual(wc.model.overlay, .none, "変換中は開かない")

    composer.confirmComposition()
    store.flushPendingComposerDrafts()
    XCTAssertEqual(try store.loadComposerDraft(scope: scope), "へんかん")
    press(true)
    XCTAssertEqual(body.stash.items, [], "リピートでは保存しない")
    press(false)
    XCTAssertEqual(body.stash.items.map(\.text), ["へんかん"])
    store.flushPendingComposerDrafts()
    XCTAssertNil(try store.loadComposerDraft(scope: scope))
    press(false)
    XCTAssertEqual(wc.model.overlay, .harnessStashPopover)
    press(true)
    XCTAssertEqual(wc.model.overlay, .harnessStashPopover, "リピートで閉じない")
  }

  func testStashOperationsLeaveComposerTextCaretAndUndoIntact() throws {
    let env = try makeLivePaletteWindow("ws-stash-composer")
    let (wc, body) = (env.wc, env.body)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let composer = try mountedComposer(of: env.stream)
    env.window.makeFirstResponder(composer)
    composer.insertText("書きかけ", replacementRange: composer.selectedRange())
    flush(env.window)
    let caret = NSRange(location: 2, length: 0)
    composer.setSelectedRange(caret)
    body.stash.add("!say 送る文")
    body.stash.add("消す文")

    wc.showHarnessStashPopover(for: env.tab)
    let popover = try XCTUnwrap(wc.model.harnessStashPopover)
    popover.beginEditing(.add)
    popover.editedText = "加える文"
    popover.commitEditing()
    popover.beginEditing(.item(seq: 1))
    popover.editedText = "!say 書き換えて送る文"
    popover.commitEditing()
    popover.remove(seq: 2)
    popover.send(seq: 1)
    flush(env.window)
    XCTAssertEqual(body.stash.items.map(\.text), ["加える文"], "前提: 4 つの操作が済んだ")

    XCTAssertEqual(composer.string, "書きかけ")
    XCTAssertEqual(composer.selectedRange(), caret)
    try XCTUnwrap(composer.undoManager).undo()
    XCTAssertEqual(composer.string, "", "取り消し履歴が残る")
  }

  func testStashPopoverStaysUsableDuringInquiry() throws {
    let env = try makeLivePaletteWindow("ws-stash-inquiry")
    let (wc, hub) = (env.wc, env.hub)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    env.body.stash.add("!say later")
    wc.showHarnessStashPopover(for: env.tab)
    let popover = try XCTUnwrap(wc.model.harnessStashPopover)
    popover.beginEditing(.add)
    popover.editedText = "書いている途中"
    hub.submitHuman("!permission stash-hold")
    _ = try Support.waitForPermission(in: hub, title: "stash-hold")
    pumpMain(until: { env.stream.hasActiveInquiry }, "確認カードが出る")
    XCTAssertTrue(wc.model.harnessStashPopover === popover)
    XCTAssertEqual(popover.editedText, "書いている途中")

    wc.dismissPalette()
    flush(env.window)
    deliverKeyDown(.key("s", .control), to: env.window)
    try XCTUnwrap(wc.model.harnessStashPopover, "確認待ちの間も ⌃S で開く").send(seq: 1)
    XCTAssertEqual(wc.model.overlay, .none, "送信したら閉じる")
    XCTAssertEqual(hub.queuedHumanInputs.map(\.shown), ["!say later"])
  }

  func testReplacingStashPopoverSavesTextBeingWritten() throws {
    let env = try makeLivePaletteWindow("ws-stash-replace")
    let wc = env.wc
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    wc.showHarnessStashPopover(for: env.tab)
    let popover = try XCTUnwrap(wc.model.harnessStashPopover)
    popover.beginEditing(.add)
    popover.editedText = "書いている途中"
    wc.showHelp()
    XCTAssertNil(wc.model.harnessStashPopover)
    XCTAssertEqual(env.body.stash.items.map(\.text), ["書いている途中"])
  }

  func testSendingBareModelCommandReplacesStashWithModelPopover() throws {
    let env = try makeLivePaletteWindow("ws-stash-model")
    let wc = env.wc
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    env.body.stash.add("/model")
    wc.showHarnessStashPopover(for: env.tab)
    try XCTUnwrap(wc.model.harnessStashPopover).send(seq: 1)
    XCTAssertEqual(wc.model.overlay, .harnessModelPalette)
    XCTAssertEqual(env.body.stash.items, [])
  }

  private func mountedComposer(of stream: HarnessStreamModel) throws -> MessageTextView {
    pumpMain(until: { stream.focusCoordinator.composerTextView != nil }, "入力欄がマウントされる")
    return try XCTUnwrap(stream.focusCoordinator.composerTextView)
  }
}
