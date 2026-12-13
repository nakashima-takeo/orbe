import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 下端ピン追従スクロール・ワンショット `scrollRequest` クリア・`animated` 分離・
/// 送信時 `lastJumpedTurnIndex` 解除、および `localControlKey` / `dockKey` 全分類を守る。
extension HarnessStreamNavigationAndKeyTests {
  /// 下端ピン追従（既定ピン→即時追従、`jumpTurn` / `updateBottomPin(false)` で停止、
  /// `updateBottomPin(true)` / 送信で再開・`lastJumpedTurnIndex` クリア）と
  /// ワンショット `scrollRequest` 消費・セッション切替クリアを守る。
  func testBottomPinAutoScrollOneShotScrollRequestAndJumpCursorReset() throws {
    let sessions = [
      HarnessStreamSessionSummary(
        id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
        model: "claude-opus-4-6", state: .working, isConnected: true),
      HarnessStreamSessionSummary(
        id: "s2", seq: 2, kind: .codex, parentId: "s1", role: "worker", roleSource: .user,
        model: "gpt-5.4-codex", state: .idle, isConnected: true),
    ]
    let entries: [HarnessEntry] = [
      .delivered(items: [HarnessDeliveredItem(kind: .human, summary: "t0", shown: "質問0")]),
      .message(text: "回答0"),
      .delivered(items: [HarnessDeliveredItem(kind: .human, summary: "t1", shown: "質問1")]),
      .message(text: "回答1"),
    ]
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: sessions,
      entriesBySession: ["s1": entries, "s2": [.message(text: "子回答")]]
    )
    XCTAssertTrue(model.scrollTracker(for: "s1").isPinnedToBottom, "既定は下端ピン有効")

    // 1. ピン中の追記は animated: false のワンショット要求を発行し、consumeScrollRequest で消える。
    model.handleBodyChange(.hubEvent(.entriesAppended(sessionId: "s1", entries: [])))
    let autoReq = try XCTUnwrap(model.sessionStates["s1"]?.scrollRequest)
    XCTAssertEqual(autoReq.anchor, .bottom)
    XCTAssertFalse(autoReq.animated, "自動追従は即時スクロール（animated: false）")
    model.consumeScrollRequest(serial: autoReq.serial &+ 99, in: "s1")
    XCTAssertNotNil(model.sessionStates["s1"]?.scrollRequest, "古い/不一致 serial ではクリアしない")
    model.consumeScrollRequest(serial: autoReq.serial, in: "s1")
    XCTAssertNil(model.sessionStates["s1"]?.scrollRequest, "一致 serial の消費でワンショットクリアされる")

    // 2. jumpTurn は animated: true でピンを解除し、以後の追記では自動追従しない。
    model.jumpTurn(.previous)
    let jumpReq = try XCTUnwrap(model.sessionStates["s1"]?.scrollRequest)
    XCTAssertTrue(jumpReq.animated, "ターンジャンプは animated: true")
    XCTAssertFalse(model.scrollTracker(for: "s1").isPinnedToBottom)
    XCTAssertNotNil(model.scrollTracker(for: "s1").lastJumpedTurnIndex)
    model.consumeScrollRequest(serial: jumpReq.serial, in: "s1")

    model.handleBodyChange(.hubEvent(.entriesAppended(sessionId: "s1", entries: [])))
    XCTAssertNil(model.sessionStates["s1"]?.scrollRequest, "ピン解除中は追記で自動追従しない")

    // 3. updateBottomPin(true) で追従再開し、自動追従時に lastJumpedTurnIndex もクリアされる。
    model.updateBottomPin(true, in: "s1")
    model.handleBodyChange(.hubEvent(.entriesAppended(sessionId: "s1", entries: [])))
    XCTAssertNotNil(model.sessionStates["s1"]?.scrollRequest)
    XCTAssertNil(model.scrollTracker(for: "s1").lastJumpedTurnIndex, "自動追従でジャンプカーソル解除")

    // 4. セッション切替・手動スクロール開始で未消費 scrollRequest をクリアする。
    model.inspectSession("s2")
    XCTAssertNil(model.sessionStates["s1"]?.scrollRequest, "セッション切替で元セッションの要求をクリア")
    model.inspectSession("s1")
    model.jumpTurn(.previous)
    XCTAssertNotNil(model.sessionStates["s1"]?.scrollRequest)
    model.markUserScrollStarted(in: "s1")
    XCTAssertNil(model.sessionStates["s1"]?.scrollRequest, "手動スクロール開始で要求をクリア")
  }

  /// 実 `HarnessHub` への `submitComposer()`（`scrollToBottom`）で下端ピン復帰と
  /// `lastJumpedTurnIndex` クリアが行われ、実 `HarnessSessionStreamView` マウントで要求が消費される。
  func testSubmitComposerScrollToBottomClearsLastJumpedTurnIndexAndViewConsumesRequest() throws {
    let hub = try Support.awaitMain { try await HarnessHub.start(Support.makeOptions()) }
    defer { Support.shutdown(hub) }
    let body = HarnessTabBody(
      conversationId: try XCTUnwrap(UUID(uuidString: hub.conversationId)),
      cwd: hub.cwd, hostView: HarnessTabHostView(), binding: .fresh())
    defer { body.detachForClose() }
    let model = HarnessStreamModel(body: body)
    body.onChange = { [weak model] change in
      MainActor.assumeIsolated { model?.handleBodyChange(change) }
    }
    body.attachHub(hub)
    hub.submitHuman("!say first")
    Support.waitForOutcomes(in: hub, atLeast: 1)

    model.jumpTurn(.previous)
    XCTAssertNotNil(model.scrollTracker(for: "s1").lastJumpedTurnIndex)
    XCTAssertFalse(model.scrollTracker(for: "s1").isPinnedToBottom)

    model.composer.updateDraftFromUser("!say second")
    model.submitComposer()
    XCTAssertTrue(model.scrollTracker(for: "s1").isPinnedToBottom, "送信で下端ピンへ復帰")
    XCTAssertNil(model.scrollTracker(for: "s1").lastJumpedTurnIndex, "送信の末尾移動でジャンプカーソル解除")
    let submitReq = try XCTUnwrap(model.sessionStates["s1"]?.scrollRequest)
    XCTAssertFalse(submitReq.animated)

    // 実 HarnessSessionStreamView の初期 onChange がワンショット要求を消費して nil に戻す。
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 320),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let hosting = NSHostingView(
      rootView: HarnessSessionStreamView(data: model.makeSessionStreamData())
        .frame(width: 640, height: 320)
        .environment(\.localization, LocalizationStore(language: .ja))
        .environment(\.chromeFontResolver, ChromeFontResolver())
    )
    window.contentView = hosting
    defer { window.contentView = nil }
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return model.sessionStates["s1"]?.scrollRequest == nil
      },
      timeout: Support.timeout, "ビューの onChange でワンショット scrollRequest が消費される")
  }

  /// 非ユーザー操作によるレイアウト成長（`isUserScrolling == false` の `onScrollGeometryChange`）で
  /// 下端ピンが誤解除されないことを実 `HarnessSessionStreamView` マウントで守る。
  func testNonUserScrollGeometryGrowthDoesNotUnpinBottom() {
    let entries: [HarnessEntry] = (0..<24).map { idx in
      .message(text: "行 \(idx): 長めのメッセージでビュー高さを十分に超えるコンテンツを生成する")
    }
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      entriesBySession: ["s1": entries]
    )
    XCTAssertTrue(model.scrollTracker(for: "s1").isPinnedToBottom)
    XCTAssertNil(model.sessionStates["s1"]?.scrollRequest)

    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 420, height: 140),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let hosting = NSHostingView(
      rootView: HarnessSessionStreamView(data: model.makeSessionStreamData())
        .frame(width: 420, height: 140)
        .environment(\.localization, LocalizationStore(language: .ja))
        .environment(\.chromeFontResolver, ChromeFontResolver())
    )
    window.contentView = hosting
    defer { window.contentView = nil }
    window.contentView?.layoutSubtreeIfNeeded()
    flush(window)
    nextTurn()
    XCTAssertTrue(
      model.scrollTracker(for: "s1").isPinnedToBottom,
      "手動スクロール以外の geometry 変化では下端ピンを解除しない")
  }

  /// `localControlKey(for:)` の全分類＋余分修飾拒否、および `dockKey(for:)` の全分類＋修飾・範囲外拒否を守る。
  func testLocalControlKeyAndDockKeyClassificationAndModifierRejection() {
    XCTAssertEqual(HarnessStreamKeyAction.localControlKey(for: .key("\u{1b}", [])), .escape)
    XCTAssertEqual(HarnessStreamKeyAction.localControlKey(for: .key("\t", [])), .tab)
    XCTAssertEqual(HarnessStreamKeyAction.localControlKey(for: .key("\u{19}", .shift)), .backtab)
    XCTAssertEqual(HarnessStreamKeyAction.localControlKey(for: .key("\t", .shift)), .backtab)
    XCTAssertEqual(HarnessStreamKeyAction.localControlKey(for: .key("c", .control)), .controlC)
    XCTAssertEqual(HarnessStreamKeyAction.localControlKey(for: .key("\u{03}", .control)), .controlC)

    for rejected in [
      NSEvent.key("\u{1b}", .command), NSEvent.key("\u{1b}", .option),
      NSEvent.key("\u{1b}", .control), NSEvent.key("\u{1b}", .shift),
      NSEvent.key("\t", .command), NSEvent.key("\t", .option), NSEvent.key("\t", .control),
      NSEvent.key("\u{19}", [.shift, .option]),
      NSEvent.key("c", [.control, .shift]), NSEvent.key("c", .command), NSEvent.key("c", .option),
    ] {
      XCTAssertNil(
        HarnessStreamKeyAction.localControlKey(for: rejected), "余分修飾付き制御キーは拒否する")
    }

    let up = String(UnicodeScalar(NSEvent.SpecialKey.upArrow.rawValue)!)
    let down = String(UnicodeScalar(NSEvent.SpecialKey.downArrow.rawValue)!)
    let left = String(UnicodeScalar(NSEvent.SpecialKey.leftArrow.rawValue)!)
    let right = String(UnicodeScalar(NSEvent.SpecialKey.rightArrow.rawValue)!)
    XCTAssertEqual(HarnessStreamKeyAction.dockKey(for: .key(up, [])), .up)
    XCTAssertEqual(HarnessStreamKeyAction.dockKey(for: .key(down, [])), .down)
    XCTAssertEqual(HarnessStreamKeyAction.dockKey(for: .key(left, [])), .left)
    XCTAssertEqual(HarnessStreamKeyAction.dockKey(for: .key(right, [])), .right)
    XCTAssertEqual(HarnessStreamKeyAction.dockKey(for: .key(" ", [])), .space)
    XCTAssertEqual(HarnessStreamKeyAction.dockKey(for: .key("\r", [])), .confirm)
    XCTAssertEqual(HarnessStreamKeyAction.dockKey(for: .key("\n", [])), .confirm)
    for digit in 1...9 {
      XCTAssertEqual(
        HarnessStreamKeyAction.dockKey(for: .key("\(digit)", [])), .digit(digit - 1))
    }

    for rejected in [
      NSEvent.key("0", []), NSEvent.key("a", []), NSEvent.key(up, .shift),
      NSEvent.key(down, .option), NSEvent.key("1", .command), NSEvent.key(" ", .control),
    ] {
      XCTAssertNil(HarnessStreamKeyAction.dockKey(for: rejected), "対象外・修飾付きキーは dockKey nil")
    }
  }
}
