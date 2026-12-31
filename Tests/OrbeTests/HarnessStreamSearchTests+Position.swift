import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension HarnessStreamSearchTests {
  private var needle: String { DesignSceneFixtures.harnessSearchNeedle }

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

  func testTypingSelectsFirstMatchInViewWithinLongRequest() throws {
    let lines = [2, 500, 998]
    let request = (1...1_000).map { line in
      lines.contains(line) ? "\(line). ✳🚀 sessionToken" : "\(line). 確認項目"
    }.joined(separator: "\n")
    let stage = try makeStage(DesignSceneFixtures.harnessSearchRequestSource(request: request))
    stage.scrollToBottom()
    stage.openSearch(typing: needle)
    XCTAssertEqual(stage.search.bar.matchTotal, 3)
    XCTAssertEqual(stage.search.bar.matchSelected, 3)
    let turn = try XCTUnwrap(stage.currentMatchLocation?.view as? HarnessUserTurnTextView)
    XCTAssertTrue(turn.searchString.utf16.elementsEqual(request.utf16))
    let rowHeight =
      Theme.Typography.harnessUserBody.pointSize * Theme.Typography.harnessUserBodyLineHeight
    XCTAssertEqual(turn.logicalBounds.height, 1_000 * rowHeight, accuracy: 1)
    XCTAssertEqual(turn.fittingSize(for: .zero), CGSize(width: 0, height: ceil(rowHeight)))
    let layout = turn.harnessLayoutManager
    let ranges = layout.searchRanges
    XCTAssertEqual(ranges.count, lines.count)
    for (line, range) in zip(lines, ranges) {
      let match = try XCTUnwrap(Range(range, in: request))
      XCTAssertEqual(String(request[match]), needle)
      let rect = try XCTUnwrap(turn.searchMatchRect(for: range))
      XCTAssertFalse(rect.isEmpty)
      XCTAssertEqual(rect.midY, (CGFloat(line) - 0.5) * rowHeight, accuracy: 1)
    }
    func highlightedLines() -> [Int] {
      zip(lines, ranges).compactMap { line, range in
        let color =
          layout.temporaryAttribute(
            .foregroundColor, atCharacterIndex: range.location, effectiveRange: nil) as? NSColor
        return color == Theme.Color.textPrimary ? line : nil
      }
    }
    XCTAssertEqual(highlightedLines(), [998])

    deliverKeyDown(.specialKey(.carriageReturn, .shift), to: stage.window)
    stage.waitFor({ stage.search.bar.matchSelected == 2 }, "1 つ前の一致へ戻る")
    stage.awaitCurrentMatch("発話の中ほど")
    XCTAssertEqual(highlightedLines(), [500])

    reopenSearch(stage)
    XCTAssertEqual(stage.search.bar.matchSelected, 2)
  }

  func testTypingSelectsFirstMatchInViewWithinItemFarTallerThanView() throws {
    let code = (1...2_000).map { line in
      [2, 1_000, 1_998].contains(line) ? "let token\(line) = store.sessionToken" : "step(\(line))"
    }
    let stage = try makeStage(
      DesignSceneFixtures.harnessSearchRequestSource(
        request: "手順のコードを見せてください。",
        reply: "```swift\n\(code.joined(separator: "\n"))\n```"),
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

  func testReturnRevealsMatchesAcrossTallCode() throws {
    try assertEveryMatchIsRevealed(lines: 400, size: NSSize(width: 920, height: 680))
    try assertEveryMatchIsRevealed(lines: 400, size: NSSize(width: 1_440, height: 900))
    try assertEveryMatchIsRevealed(lines: 120, size: NSSize(width: 1_440, height: 900))
  }

  func testReturnRevealsMatchesAcrossCodeFarTallerThanView() throws {
    try assertEveryMatchIsRevealed(lines: 2_000, size: NSSize(width: 920, height: 300))
  }

  func testReturnRevealsLogLineWhenMatchEndsBeforeCombiningMark() throws {
    let lines = (1...200).map { $0 == 150 ? "Cafe\u{0301}.txt" : "file-\($0).txt" }
    let output = lines.joined(separator: "\n")
    let stage = try makeStage(
      DesignSceneFixtures.harnessSearchStepsSource(outputs: [output]),
      size: NSSize(width: 920, height: 300))
    stage.stream.toggleExpandAllLogs()
    stage.settle()
    XCTAssertTrue(stage.window.performKeyEquivalent(with: .specialKey(.upArrow, .command)))
    stage.settle()
    stage.openSearch(typing: "Cafe")
    XCTAssertEqual(stage.search.bar.matchTotal, 1)
    let location = try XCTUnwrap(stage.currentMatchLocation)
    XCTAssertTrue(location.view.searchString.utf16.elementsEqual(output.utf16))
    XCTAssertFalse(location.view.visibleRect.intersects(location.rect))
    let lineHeight = location.view.bounds.height / CGFloat(lines.count)
    let lineCenter = 149.5 * lineHeight
    XCTAssertEqual(location.rect.midY, lineCenter, accuracy: lineHeight)

    pressReturn([], selecting: 1, in: stage, "展開ログの 150 行目")
    let visible = try XCTUnwrap(stage.currentMatchLocation).view.visibleRect
    XCTAssertTrue((visible.minY...visible.maxY).contains(lineCenter))
  }

  func testReturnWrapsAcrossLongConversation() throws {
    let stage = try makeTallCodeStage(
      lines: 120, turns: 60, size: NSSize(width: 920, height: 680))
    let last = 120
    XCTAssertEqual(stage.search.bar.matchTotal, last)
    for round in 1...3 {
      pressReturn(.shift, selecting: last, in: stage, "\(round) 回目の末尾への循環")
      pressReturn([], selecting: 1, in: stage, "\(round) 回目の先頭への循環")
    }
  }

  func testApproachDoesNotCountOscillationAsProgress() {
    var approach = HarnessSearchItemApproach()
    let distances: [HarnessSearchItemApproach.Distance] = [
      .items(4, .next), .items(6, .previous), .items(3, .next), .items(6, .previous),
      .items(3, .next), .unknown, .items(3, .next),
    ]
    let results = distances.map { approach.next(distance: $0) }
    XCTAssertEqual(results.map(\.isCloser), [true, false, true, false, false, false, false])
    XCTAssertEqual(
      results.map(\.step),
      [
        .jump, .neighbor(.previous), .neighbor(.next), .neighbor(.previous), .neighbor(.next),
        .backtrack(pages: 1), .neighbor(.next),
      ])
  }

  private func makeTallCodeStage(
    lines: Int, turns: Int = 3, size: NSSize
  ) throws -> HarnessSearchStage {
    let stage = try makeStage(
      DesignSceneFixtures.harnessSearchTallCodeSource(lines: lines, turns: turns), size: size)
    XCTAssertTrue(stage.window.performKeyEquivalent(with: .specialKey(.upArrow, .command)))
    stage.settle()
    stage.openSearch(typing: needle)
    XCTAssertEqual(stage.search.bar.matchSelected, 1)
    return stage
  }

  private func assertEveryMatchIsRevealed(lines: Int, size: NSSize) throws {
    let stage = try makeTallCodeStage(lines: lines, size: size)
    let label = "\(lines) 行のコード・高さ \(Int(size.height))"
    for selected in [1, 2, 3, 4, 5, 6, 1] {
      pressReturn([], selecting: selected, in: stage, label)
    }
    for selected in [6, 5, 4, 3, 2, 1, 6] {
      pressReturn(.shift, selecting: selected, in: stage, label)
    }
  }

  private func pressReturn(
    _ modifiers: NSEvent.ModifierFlags, selecting selected: Int, in stage: HarnessSearchStage,
    _ label: String
  ) {
    deliverKeyDown(.specialKey(.carriageReturn, modifiers), to: stage.window)
    stage.waitFor({ stage.search.bar.matchSelected == selected }, "\(label): \(selected) 番目へ進む")
    stage.awaitCurrentMatch("\(label): \(selected) 番目")
  }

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

  func testMatchInMiddleOfTruncatedPathIsTreatedAsHidden() throws {
    let folders = (1...30).map { $0 == 16 ? "Cafe\u{0301}" : "folder\($0)" }
    let path = "Sources/" + folders.joined(separator: "/") + "/Request.swift"
    let stage = try makeStage(DesignSceneFixtures.harnessSearchDiffSource(path: path))
    stage.stream.toggleExpandAllLogs()
    stage.settle()
    for (needle, isTruncated) in [
      ("Sources/", false), ("folder15/", true), ("Cafe", true), ("Request.sw", false),
    ] {
      stage.openSearch(typing: needle)
      XCTAssertEqual(stage.search.bar.matchTotal, 2, "\(needle): ステップの行と差分のパス")
      stage.search.step(.next)
      XCTAssertEqual(stage.search.current?.fragment.parts.last, .path, needle)
      XCTAssertEqual(stage.currentMatchLocation?.isTruncated, isTruncated, needle)
      stage.stream.closeSearch()
      stage.settle()
    }
  }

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

  func testLinkPreviewAtTopLeftAvoidsSearchBarUntilSearchCloses() throws {
    let stage = try makeLongStage()
    stage.scrollToBottom()
    stage.openSearch(typing: "項目")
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

  private func reopenSearch(_ stage: HarnessSearchStage) {
    deliverKeyDown(.key("\u{1b}", []), to: stage.window)
    stage.waitFor({ stage.focus == .composer }, "検索を閉じて入力欄へ戻る")
    stage.openSearch(typing: needle)
  }
}
