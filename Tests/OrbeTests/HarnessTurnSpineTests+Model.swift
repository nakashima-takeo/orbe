import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 発言ジャンプバーのモデル統合（単一ジャンプ経路・実測双方向同期・着地ハイライトの単一状態機械・解放）を守る。
extension HarnessTurnSpineTests {
  /// バーのクリックと `⌥↓` は同じ経路で、下端ピンを外して先頭へ滑らかにスクロールし、現在ターンと着地ハイライトを揃える。
  func testJumpToTurnAndOptionArrowShareSingleContract() throws {
    let model = multiTurnModel(turns: 4, previewNow: Date(timeIntervalSince1970: 0))
    XCTAssertEqual(model.turnSpine.items.count, 4)

    model.jumpToTurn(index: 1)
    let tracker = model.scrollTracker(for: "s1")
    let request = try XCTUnwrap(model.sessionStates["s1"]?.scrollRequest)
    XCTAssertEqual(request.targetId, model.displayedTurnAnchorIDs[1])
    XCTAssertEqual(request.anchor, .top)
    XCTAssertTrue(request.animated)
    XCTAssertFalse(tracker.isPinnedToBottom)
    XCTAssertEqual(tracker.lastJumpedTurnIndex, 1)
    XCTAssertEqual(model.turnSpine.activeTurnIndex, 1)
    XCTAssertEqual(model.turnSpine.landingHighlight?.anchorId, model.displayedTurnAnchorIDs[1])
    XCTAssertEqual(model.turnSpine.landingHighlight?.phase, .lit, "静止プレビューは点灯のまま止める")

    model.jumpTurn(.next)
    XCTAssertEqual(model.turnSpine.activeTurnIndex, 2, "クリック着地先から ⌥↓ で次へ進む")
    XCTAssertEqual(model.turnSpine.landingHighlight?.anchorId, model.displayedTurnAnchorIDs[2])

    model.jumpToTurn(index: 9)
    XCTAssertEqual(model.turnSpine.activeTurnIndex, 2, "範囲外は無視する")
  }

  /// 手動スクロールの可視アイテムと実測下端到達から現在ターンが決まり、追従方針（既定ピン）には引きずられない。
  func testActiveTurnFollowsMeasuredScrollPosition() throws {
    let model = multiTurnModel(turns: 4, isLive: false)
    XCTAssertEqual(model.turnSpine.activeTurnIndex, 0, "未計測の過去ログは先頭")
    let anchors = model.displayedTurnAnchorIDs

    model.updateItemVisibility(itemId: anchors[2], isVisible: true, in: "s1")
    XCTAssertEqual(model.turnSpine.activeTurnIndex, 2)
    model.updateNearBottom(false, in: "s1")
    XCTAssertEqual(model.turnSpine.activeTurnIndex, 2, "下端でなければ最上可視ターン")
    model.updateNearBottom(true, in: "s1")
    XCTAssertEqual(model.turnSpine.activeTurnIndex, 3, "実測で下端に届けば最新ターン")

    model.jumpToTurn(index: 0)
    model.updateItemVisibility(itemId: anchors[1], isVisible: true, in: "s1")
    XCTAssertEqual(model.turnSpine.activeTurnIndex, 0, "ジャンプ直後はジャンプ先を保つ")
    model.markUserScrollStarted(in: "s1")
    XCTAssertEqual(model.turnSpine.activeTurnIndex, 3, "手動スクロールで実測位置へ戻る")
  }

  /// セッション切替でハイライトを消し、戻ってきたセッションは古い実測（下端到達）を捨てて保持していた可視位置から現在ターンを決める。
  func testSessionSwitchResetsMeasurementAndHighlight() throws {
    let entries = (0..<3).flatMap { [human("t\($0)"), HarnessEntry.message(text: "a\($0)")] }
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      sessions: [session("s1", state: .idle), session("s2", parent: "s1", state: .idle)],
      entriesBySession: [
        "s1": entries,
        "s2": [
          .delivered(items: [HarnessDeliveredItem(kind: .fromParent, summary: "x", shown: "x")])
        ],
      ])
    model.updateItemVisibility(itemId: model.displayedTurnAnchorIDs[1], isVisible: true, in: "s1")
    model.updateNearBottom(true, in: "s1")
    model.jumpToTurn(index: 0)

    model.inspectSession("s2")
    XCTAssertNil(model.turnSpine.landingHighlight)
    XCTAssertEqual(model.turnSpine.sessionId, "s2")
    XCTAssertEqual(model.turnSpine.items.count, 1, "1 ターンはバーを出さない（描画側で 2 件未満を隠す）")

    model.inspectSession(nil)
    XCTAssertEqual(model.turnSpine.activeTurnIndex, 1, "再訪時は切替前の下端到達やジャンプ先に引きずられない")
  }

  /// 着地ハイライトは単一タスクで点灯保持 → フェード → 消灯と進み、同一ターンの連打は点灯からやり直す。
  func testLandingHighlightSingleStateMachine() throws {
    let model = multiTurnModel(turns: 3)
    model.jumpToTurn(index: 0)
    XCTAssertEqual(model.turnSpine.landingHighlight?.phase, .lit)
    let firstSerial = try XCTUnwrap(model.turnSpine.landingHighlight?.serial)
    pump(
      until: {
        if case .fading = model.turnSpine.landingHighlight?.phase { return true }
        return false
      }, timeout: 1.0)
    model.jumpToTurn(index: 0)
    XCTAssertEqual(model.turnSpine.landingHighlight?.phase, .lit, "同一ターン連打は点灯からやり直す")
    XCTAssertGreaterThan(try XCTUnwrap(model.turnSpine.landingHighlight?.serial), firstSerial)
    pump(until: { model.turnSpine.landingHighlight == nil }, timeout: 2.0)
    XCTAssertNil(model.turnSpine.landingHighlight, "合計 1.1 秒で消える")
  }

  /// セッション切替・タブ閉鎖・タブ本体が無い状態での再読込のどれで消しても、点灯中だったハイライトが保持時間後に復活しない。
  func testReleasedHighlightIsNotRevivedAfterHoldDuration() {
    let switched = multiTurnModel(
      turns: 3, extraSessions: [session("s2", parent: "s1", state: .idle)])
    let closed = multiTurnModel(turns: 3)
    let unbound = multiTurnModel(turns: 3)
    for model in [switched, closed, unbound] {
      model.jumpToTurn(index: 1)
    }

    switched.inspectSession("s2")
    closed.cancelBackgroundWork()
    unbound.previewSource = nil
    unbound.reloadAll()

    XCTAssertTrue(unbound.turnSpine.items.isEmpty, "タブ本体が無ければバーも消す")
    _ = holds(for: HarnessTurnSpineModel.landingHoldDuration + 0.2) {
      [switched, closed, unbound].allSatisfy { $0.turnSpine.landingHighlight == nil }
    }
    XCTAssertNil(switched.turnSpine.landingHighlight, "セッション切替")
    XCTAssertNil(closed.turnSpine.landingHighlight, "タブ閉鎖")
    XCTAssertNil(unbound.turnSpine.landingHighlight, "タブ本体が無い状態での再読込")
  }

  func multiTurnModel(
    turns: Int, isLive: Bool = true, previewNow: Date? = nil,
    extraSessions: [HarnessStreamSessionSummary] = []
  ) -> HarnessStreamModel {
    let entries = (0..<turns).flatMap { [human("t\($0)"), HarnessEntry.message(text: "a\($0)")] }
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [session("s1", state: .idle)] + extraSessions,
      entriesBySession: ["s1": entries], previewNow: previewNow)
    model.configurePreviewInteraction(isLive: isLive)
    return model
  }

  func pump(until condition: () -> Bool, timeout: TimeInterval) {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline {
      RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
  }
}
