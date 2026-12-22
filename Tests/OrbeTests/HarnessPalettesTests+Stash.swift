import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 実 `WindowController` 上の `⌃S` と Stash ポップオーバーの寿命を守る。
///
/// 壊れると何が起きるか: `⌃S` で書きかけの文が消える・一覧が開かない、変換中の字が壊れる、確認の到着や別の画面の表示で
/// 書いている途中の文が失われる、Stash の操作で入力欄の書きかけや取り消し履歴が消える。
extension HarnessPalettesTests {
  /// `⌃S` は、書いている文（入力欄・編集欄）があれば保存してポップオーバーの開閉を変えず、無ければ開閉する。入力欄の文は
  /// その場で DB に書く。
  func testControlSSavesWrittenTextOrTogglesPopover() throws {
    let env = try makeLivePaletteWindow("ws-stash-key")
    let (wc, body, stream) = (env.wc, env.body, env.stream)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    env.hub.submitHuman("!say 最初")
    pumpMain(until: { env.hub.isMaterialized && !env.hub.hasRunningTurn }, "会話の行ができる")
    let pressControlS = { self.deliverKeyDown(.key("s", .control), to: env.window) }

    stream.composer.updateDraftFromUser("一")
    pressControlS()
    XCTAssertEqual(body.stash.items.map(\.text), ["一"])
    XCTAssertEqual(stream.composer.draft, "")
    XCTAssertEqual(wc.model.overlay, .none)
    XCTAssertEqual(
      try wc.harnessConversationStore.loadStash(conversationId: body.conversationId.uuidString),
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

  /// 変換中の `⌃S` は入力欄に任せ、キーリピートは保存も開閉もしない。
  func testControlSLeavesCompositionAloneAndIgnoresRepeat() throws {
    let env = try makeLivePaletteWindow("ws-stash-ime")
    let (wc, window, body, stream) = (env.wc, env.window, env.body, env.stream)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let press = { (isRepeat: Bool) in
      self.deliverKeyDown(.key("s", .control, isRepeat: isRepeat), to: window)
    }
    let composer = try mountedComposer(of: stream)
    window.makeFirstResponder(composer)
    composer.setMarkedText(
      "へんかん", selectedRange: NSRange(location: 4, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    press(false)
    XCTAssertEqual(body.stash.items, [], "変換中は保存しない")
    XCTAssertEqual(wc.model.overlay, .none, "変換中は開かない")

    composer.confirmComposition()
    press(true)
    XCTAssertEqual(body.stash.items, [], "リピートでは保存しない")
    press(false)
    XCTAssertEqual(body.stash.items.map(\.text), ["へんかん"])
    press(false)
    XCTAssertEqual(wc.model.overlay, .harnessStashPopover)
    press(true)
    XCTAssertEqual(wc.model.overlay, .harnessStashPopover, "リピートで閉じない")
  }

  /// Stash の追加・編集・削除・送信は、入力欄の書きかけの文・カーソル・取り消し履歴を変えない。
  func testStashOperationsLeaveComposerTextCaretAndUndoIntact() throws {
    let env = try makeLivePaletteWindow("ws-stash-composer")
    let (wc, body) = (env.wc, env.body)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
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

  /// 確認の到着ではポップオーバーも書いている文も保たれる。確認待ちの間も `⌃S` で開いて送れ、送った Stash は予約に入る。
  func testStashPopoverStaysUsableDuringInquiry() throws {
    let env = try makeLivePaletteWindow("ws-stash-inquiry")
    let (wc, hub) = (env.wc, env.hub)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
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
    XCTAssertEqual(hub.queuedHumanInputs, ["!say later"])
  }

  /// 別のオーバーレイへ差し替わるときは、書いている文を保存してから閉じる。
  func testReplacingStashPopoverSavesTextBeingWritten() throws {
    let env = try makeLivePaletteWindow("ws-stash-replace")
    let wc = env.wc
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    wc.showHarnessStashPopover(for: env.tab)
    let popover = try XCTUnwrap(wc.model.harnessStashPopover)
    popover.beginEditing(.add)
    popover.editedText = "書いている途中"
    wc.showHelp()
    XCTAssertNil(wc.model.harnessStashPopover)
    XCTAssertEqual(env.body.stash.items.map(\.text), ["書いている途中"])
  }

  /// 引数なし `/model` の送信はモデルポップオーバーへ差し替わり、直後の閉じる処理が差し替え先を閉じない。
  func testSendingBareModelCommandReplacesStashWithModelPopover() throws {
    let env = try makeLivePaletteWindow("ws-stash-model")
    let wc = env.wc
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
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
