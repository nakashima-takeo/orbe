import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 選ぶ一致と画面上の位置の対応、および検索で開いた詳細の保持。
extension HarnessStreamSearchTests {
  private var needle: String { DesignSceneFixtures.harnessSearchNeedle }

  /// 1 つの長い回答の途中や末尾を見ながら語を打つと、回答の冒頭ではなく、見えている位置以降の最初の一致を選ぶ。
  func testTypingSelectsFirstMatchInViewWithinLongReply() throws {
    let code = (1...160).map { line in
      line == 4 || line == 80 ? "let token\(line) = store.sessionToken" : "step(\(line))"
    }
    let reply = """
      ```swift
      \(code.joined(separator: "\n"))
      ```

      `sessionToken` を読む経路は 2 つです。

      どちらの `sessionToken` も、起動の手順へ移します。
      """
    let stage = try makeStage(DesignSceneFixtures.harnessSearchSource(reply: reply))
    let (middle, tail, last) = (8, 9, 10)
    stage.scrollToBottom()
    let bottom = try stage.scrollOffset()
    stage.openSearch(typing: needle)
    XCTAssertEqual(stage.search.bar.matchTotal, last)
    XCTAssertEqual(stage.search.bar.matchSelected, tail)
    deliverKeyDown(.specialKey(.carriageReturn), to: stage.window)
    stage.waitFor({ stage.search.bar.matchSelected == last }, "見えている次の一致へ進む")
    stage.awaitCurrentMatch("回答の最後")
    XCTAssertEqual(try stage.scrollOffset(), bottom, accuracy: 0.5, "見えている一致へは動かさずに移る")

    reopenSearch(stage)
    XCTAssertEqual(stage.search.bar.matchSelected, tail)
    deliverKeyDown(.specialKey(.carriageReturn, .shift), to: stage.window)
    stage.waitFor({ stage.search.bar.matchSelected == middle }, "同じ回答の 1 つ前の一致へ戻る")
    stage.awaitCurrentMatch("コードの中ほど")

    reopenSearch(stage)
    XCTAssertEqual(stage.search.bar.matchSelected, middle, "同じコードの中でも、上に外れた一致は選ばない")
  }

  /// 長い発話でも、上に外れた一致ではなく、見えている一致を選ぶ。
  func testTypingSelectsFirstMatchInViewWithinLongRequest() throws {
    let request = (1...90).map { line in
      [2, 45, 88].contains(line) ? "\(line). sessionToken を渡す。" : "\(line). 順に確かめる。"
    }
    let stage = try makeStage(
      DesignSceneFixtures.harnessSearchRequestSource(request: request.joined(separator: "\n")))
    stage.scrollToBottom()
    stage.openSearch(typing: needle)
    XCTAssertEqual(stage.search.bar.matchTotal, 3)
    XCTAssertEqual(stage.search.bar.matchSelected, 3)
    deliverKeyDown(.specialKey(.carriageReturn, .shift), to: stage.window)
    stage.waitFor({ stage.search.bar.matchSelected == 2 }, "1 つ前の一致へ戻る")
    stage.awaitCurrentMatch("発話の中ほど")

    reopenSearch(stage)
    XCTAssertEqual(stage.search.bar.matchSelected, 2)
  }

  /// 表示範囲の 100 倍より高い項目の途中を見ながら語を打っても、会話の先頭ではなく、見えている位置以降の一致を選ぶ。
  func testTypingSelectsFirstMatchInViewWithinItemFarTallerThanView() throws {
    let request = (1...900).map { line in
      [2, 450, 898].contains(line) ? "\(line). sessionToken を渡す。" : "\(line). 順に確かめる。"
    }
    let stage = try makeStage(
      DesignSceneFixtures.harnessSearchRequestSource(request: request.joined(separator: "\n")),
      size: NSSize(width: 920, height: 300))
    XCTAssertTrue(stage.window.performKeyEquivalent(with: .specialKey(.upArrow, .command)))
    stage.settle()
    try stage.scroll(to: try stage.documentHeight() / 3)
    let tracker = stage.stream.scrollTracker(for: stage.stream.activeDisplayedSessionId)
    stage.waitFor({ tracker.visibleItemIDs.isEmpty }, "前提: 項目が高すぎて、見えている項目に数えられない")

    stage.openSearch(typing: needle)
    XCTAssertEqual(stage.search.bar.matchTotal, 3)
    XCTAssertEqual(stage.search.bar.matchSelected, 2)
  }

  /// 省略された先に一致がある行は、語を打つだけでは広がらず、最初の `Enter` でその一致を飛ばさずに折り返して見せる。
  func testTruncatedRowUnfoldsOnlyAfterMovingToItsMatch() throws {
    let stage = try makeStage(
      DesignSceneFixtures.harnessSearchCommandsSource(titles: [
        DesignSceneFixtures.harnessSearchLongCommand, "rg -n sessionToken",
      ]))
    stage.stream.toggleExpandAllLogs()
    stage.settle()
    let folded = try stage.documentHeight()
    let offset = try stage.scrollOffset()

    stage.openSearch(typing: needle)
    XCTAssertEqual(stage.search.bar.matchTotal, 2)
    XCTAssertEqual(stage.search.bar.matchSelected, 1)
    XCTAssertEqual(stage.currentMatchLocation?.isTruncated, true, "前提: 一致は省略された先にある")
    XCTAssertEqual(try stage.documentHeight(), folded, accuracy: 0.5)
    XCTAssertEqual(try stage.scrollOffset(), offset, accuracy: 0.5)

    deliverKeyDown(.specialKey(.carriageReturn), to: stage.window)
    stage.waitFor({ stage.currentMatchLocation?.isTruncated == false }, "折り返して見せる")
    stage.awaitCurrentMatch("省略された先")
    XCTAssertEqual(stage.search.bar.matchSelected, 1)
    let unfolded = try stage.documentHeight()
    XCTAssertGreaterThan(unfolded, folded + 5)

    stage.type(" ")
    stage.awaitAnswer()
    XCTAssertEqual(stage.search.bar.matchTotal, 1)
    XCTAssertEqual(try stage.documentHeight(), unfolded, accuracy: 0.5, "語を打ち足しても行は縮まない")
    deliverKeyDown(.specialKey(.delete), to: stage.window)
    stage.awaitAnswer()
    XCTAssertEqual(stage.search.bar.matchTotal, 2)

    deliverKeyDown(.specialKey(.carriageReturn), to: stage.window)
    stage.waitFor({ stage.search.bar.matchSelected == 2 }, "見えている一致の次へ進む")
    stage.awaitCurrentMatch("次の行")
    XCTAssertEqual(try stage.documentHeight(), folded, accuracy: 0.5, "移った後は元の行を 1 行に戻す")
  }

  /// 省略された行でも、「…」の外に見えている一致は、最初の `Enter` で次へ進む。
  func testReturnAdvancesFromMatchVisibleInTruncatedRow() throws {
    let stage = try makeStage(
      DesignSceneFixtures.harnessSearchCommandsSource(titles: [
        DesignSceneFixtures.harnessSearchLongCommand, "swift test --parallel",
      ]))
    stage.stream.toggleExpandAllLogs()
    stage.settle()
    stage.openSearch(typing: "swift test")
    XCTAssertEqual(stage.search.bar.matchTotal, 2)
    XCTAssertEqual(stage.search.bar.matchSelected, 1)
    deliverKeyDown(.specialKey(.carriageReturn), to: stage.window)
    stage.waitFor({ stage.search.bar.matchSelected == 2 }, "次の一致へ進む")
  }

  /// 中央を省略するパスでは、両端の一致は見えていて、中央の一致だけが省略されている。
  func testMatchInMiddleOfTruncatedPathIsTreatedAsHidden() throws {
    let folders = (1...30).map { "folder\($0)" }
    let path = "Sources/" + folders.joined(separator: "/") + "/Request.swift"
    let stage = try makeStage(DesignSceneFixtures.harnessSearchDiffSource(path: path))
    stage.stream.toggleExpandAllLogs()
    stage.settle()
    for (needle, isTruncated) in [("Sources/", false), ("folder15/", true), ("Request.sw", false)] {
      stage.openSearch(typing: needle)
      XCTAssertEqual(stage.search.bar.matchTotal, 2, "\(needle): ステップの行と差分のパス")
      stage.search.step(.next)
      XCTAssertEqual(stage.search.current?.fragment.parts.last, .path, needle)
      XCTAssertEqual(stage.currentMatchLocation?.isTruncated, isTruncated, needle)
      stage.stream.closeSearch()
      stage.settle()
    }
  }

  /// 畳まれたステップの中の一致は、その行が上に外れていれば選ばない。
  func testTypingSkipsMatchInFoldedStepAboveView() throws {
    let long = (1...80).map { $0 == 78 ? "done: sessionToken" : "line \($0)" }
    let stage = try makeStage(
      DesignSceneFixtures.harnessSearchStepsSource(
        outputs: ["read sessionToken", long.joined(separator: "\n")]))
    stage.openSearch(typing: needle)
    XCTAssertEqual(stage.search.bar.matchSelected, 1, "畳まれた行が見えていれば、その中の一致を選ぶ")
    deliverKeyDown(.specialKey(.carriageReturn, .shift), to: stage.window)
    stage.waitFor({ stage.search.bar.matchSelected == 2 }, "2 つ目のステップの一致へ移る")
    stage.awaitCurrentMatch("2 つ目のステップの末尾")

    reopenSearch(stage)
    XCTAssertEqual(stage.search.bar.matchSelected, 2)
  }

  /// 検索で開いた単一ステップの詳細は、次のステップが加わって一覧に変わっても開いたままにする。
  func testDetailOpenedBySearchStaysOpenWhenNextStepArrives() throws {
    let stage = try makeStage(
      DesignSceneFixtures.harnessSearchStepsSource(outputs: ["read sessionToken"]))
    stage.openSearch(typing: needle)
    deliverKeyDown(.specialKey(.carriageReturn), to: stage.window)
    stage.awaitCurrentMatch("単一ステップの詳細")

    stage.show(
      DesignSceneFixtures.harnessSearchStepsSource(outputs: ["read sessionToken", "ok"]))
    stage.awaitAnswer()
    stage.awaitCurrentMatch("ステップ一覧の中の詳細")
    XCTAssertEqual(stage.search.bar.matchSelected, 1)
  }

  /// 左上へ退避したリンクの URL は検索バーの手前までに収め、検索を閉じると全幅へ広げる。
  func testLinkPreviewAtTopLeftAvoidsSearchBarUntilSearchCloses() throws {
    let stage = try makeLongStage()
    stage.scrollToBottom()
    stage.openSearch(typing: "項目")
    // 下端の左右どちらにも URL が収まらない幅にして、左上へ退避させる。
    stage.window.setContentSize(NSSize(width: 560, height: 680))
    stage.settle()
    try stage.hoverLinkAtBottom()

    let overlay = try XCTUnwrap(stage.host.linkHover)
    let width = stage.host.linkHoverViewportRect.width
    XCTAssertFalse(overlay.isHidden)
    XCTAssertEqual(overlay.model.corner, .topLeft)
    XCTAssertEqual(
      overlay.model.maxWidth,
      width - SearchBar.barWidth - Theme.Layout.harnessSearchBarTrailingInset
        - LinkHoverPlacement.inset * 2, accuracy: 0.5)

    deliverKeyDown(.key("\u{1b}", []), to: stage.window)
    XCTAssertFalse(stage.search.isPresented)
    XCTAssertFalse(overlay.isHidden)
    XCTAssertEqual(overlay.model.maxWidth, width - LinkHoverPlacement.inset * 2, accuracy: 0.5)
  }

  /// 会話の位置を変えずに検索を閉じ、同じ語で探し直す。
  private func reopenSearch(_ stage: HarnessSearchStage) {
    deliverKeyDown(.key("\u{1b}", []), to: stage.window)
    stage.waitFor({ stage.focus == .composer }, "検索を閉じて入力欄へ戻る")
    stage.openSearch(typing: needle)
  }
}
