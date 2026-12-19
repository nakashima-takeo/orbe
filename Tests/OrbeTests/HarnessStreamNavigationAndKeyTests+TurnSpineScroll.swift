import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 実スクロールの下端到達が、ビューの実測通知を経て発言ジャンプバーの現在ターンへ届くことを守る。
extension HarnessStreamNavigationAndKeyTests {
  /// 最終ターンが短く、最上可視アイテムが前のターンに属していても、下端までスクロールすれば現在ターンは最終ターンになる。
  func testReachingBottomMakesShortLastTurnActive() throws {
    let longFirstTurn: [HarnessEntry] =
      [.delivered(items: [HarnessDeliveredItem(kind: .human, summary: "t0", shown: "ターン0")])]
      + (0..<12).map { HarnessEntry.message(text: "メッセージ \($0): 高さを稼ぐための本文テキスト") }
    let shortLastTurn: [HarnessEntry] = [
      .delivered(items: [HarnessDeliveredItem(kind: .human, summary: "t1", shown: "ターン1")]),
      .message(text: "了解"),
    ]
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      sessions: [
        HarnessStreamSessionSummary(
          id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
          model: "claude-opus-4-6", state: .idle, isConnected: true)
      ],
      entriesBySession: ["s1": longFirstTurn + shortLastTurn])
    let (window, scrollView) = try mountStreamScrollWindow(model: model, height: 200)
    defer { window.contentView = nil }
    XCTAssertEqual(model.turnSpine.activeTurnIndex, 0, "前提: 先頭を表示している")

    scrollManuallyToBottom(scrollView: scrollView, window: window)

    let visible = model.scrollTracker(for: "s1").visibleItemIDs
    XCTAssertEqual(
      model.displayedItems.first { visible.contains($0.id) }?.turnIndex, 0,
      "前提: 下端でも最上可視アイテムは前のターンに属する")
    pumpMain(
      until: { model.turnSpine.activeTurnIndex == 1 }, timeout: Support.timeout,
      "下端到達の実測で最終ターンが現在ターンになる")
  }
}
