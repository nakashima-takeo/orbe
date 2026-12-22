import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 実 `WindowController` 上の `⌃S` と Stash ポップオーバーの寿命を守る。
///
/// 壊れると何が起きるか: `⌃S` で書きかけの文が消える・一覧が開かない、変換中の字が壊れる、確認の到着や別の画面の表示で
/// 書いている途中の文が失われる、Stash の送信で書きかけの入力が消える。
extension HarnessPalettesTests {
  /// `⌃S` は、入力欄に文があれば保存し（ポップオーバーの開閉は変えない）、無ければ開閉する。リピートは消費だけし、
  /// 変換中は入力欄に任せる。
  func testControlSSavesComposerOrTogglesPopover() throws {
    let env = try makeLivePaletteWindow("ws-stash-key")
    let (wc, window, body, stream) = (env.wc, env.window, env.body, env.stream)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    env.hub.submitHuman("!say 最初")
    pumpMain(until: { env.hub.isMaterialized && !env.hub.hasRunningTurn }, "会話の行ができる")
    let press = { (isRepeat: Bool) in
      self.deliverKeyDown(.key("s", .control, isRepeat: isRepeat), to: window)
    }
    pumpMain(until: { stream.focusCoordinator.composerTextView != nil }, "入力欄が載る")
    let composer = try XCTUnwrap(stream.focusCoordinator.composerTextView)
    window.makeFirstResponder(composer)
    composer.setMarkedText(
      "へんかん", selectedRange: NSRange(location: 4, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    press(false)
    XCTAssertEqual(body.stash.items, [], "変換中は保存しない")
    XCTAssertEqual(wc.model.overlay, .none, "変換中は開かない")
    composer.confirmComposition()
    composer.string = ""

    stream.composer.updateDraftFromUser("一")
    press(true)
    XCTAssertEqual(body.stash.items, [], "リピートは消費だけ")
    press(false)
    XCTAssertEqual(body.stash.items.map(\.text), ["一"])
    XCTAssertEqual(stream.composer.draft, "")
    XCTAssertEqual(wc.model.overlay, .none)
    XCTAssertEqual(
      try wc.harnessConversationStore.loadStash(
        conversationId: body.conversationId.uuidString
      ).map(\.text), ["一"], "その場で DB に書く")

    press(false)
    XCTAssertEqual(wc.model.overlay, .harnessStashPopover)
    XCTAssertEqual(stream.activePopoverKind, .stash)
    press(true)
    XCTAssertEqual(wc.model.overlay, .harnessStashPopover, "リピートで閉じない")
    stream.composer.updateDraftFromUser("二")
    press(false)
    XCTAssertEqual(wc.model.overlay, .harnessStashPopover, "保存では開閉を変えない")
    XCTAssertEqual(body.stash.items.map(\.text), ["二", "一"])

    let popover = try XCTUnwrap(wc.model.harnessStashPopover)
    popover.beginEditing(.add)
    popover.editedText = "三"
    press(false)
    XCTAssertEqual(wc.model.overlay, .harnessStashPopover, "編集中は保存して一覧へ戻る")
    XCTAssertEqual(body.stash.items.map(\.text), ["三", "二", "一"])
    press(false)
    XCTAssertEqual(wc.model.overlay, .none)
    XCTAssertNil(wc.model.harnessStashPopover)
  }

  /// 確認の到着ではポップオーバーを閉じず、確認待ちの間も予約へ送れて予約の行が出る。別のオーバーレイへの差し替えでは、
  /// 書いている文を保存してから解放する。
  func testStashPopoverSurvivesInquiryAndSavesEditOnReplacement() throws {
    let env = try makeLivePaletteWindow("ws-stash-inquiry")
    let (wc, body, stream, hub) = (env.wc, env.body, env.stream, env.hub)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    body.stash.add("!say later")
    wc.showHarnessStashPopover(for: env.tab)
    var popover = try XCTUnwrap(wc.model.harnessStashPopover)
    popover.beginEditing(.add)
    popover.editedText = "書いている途中"
    hub.submitHuman("!permission stash-hold")
    _ = try Support.waitForPermission(in: hub, title: "stash-hold")
    pumpMain(until: { stream.hasActiveInquiry }, "確認カードが出る")
    XCTAssertTrue(wc.model.harnessStashPopover === popover, "確認の到着で閉じない")
    XCTAssertEqual(popover.editedText, "書いている途中")

    wc.showHelp()
    XCTAssertNil(wc.model.harnessStashPopover)
    XCTAssertEqual(body.stash.items.map(\.text), ["書いている途中", "!say later"])
    wc.dismissHelp()
    flush(env.window)
    deliverKeyDown(.key("s", .control), to: env.window)
    popover = try XCTUnwrap(wc.model.harnessStashPopover, "確認待ちの間も ⌃S で開く")
    popover.send(seq: 1)
    XCTAssertEqual(wc.model.overlay, .none, "送信したら閉じる")
    XCTAssertEqual(hub.queuedHumanInputs, ["!say later"])
    XCTAssertTrue(stream.showsQueuedInputs)
    XCTAssertFalse(stream.showsComposerInput, "前提: 確認カードと予約の行だけ")
    XCTAssertEqual(body.stash.items.map(\.text), ["書いている途中"])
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
}
