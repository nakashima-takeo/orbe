import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class HarnessStreamSearchTests: OrbeTestCase {
  private let size = NSSize(width: 920, height: 680)

  func makeStage(
    _ source: HarnessStreamModel.PreviewSource, size: NSSize? = nil
  ) throws -> HarnessSearchStage {
    let stage = try HarnessSearchStage(source: source, size: size ?? self.size)
    placeOffscreen(stage.window)
    addTeardownBlock { @MainActor in stage.tearDown() }
    return stage
  }

  func makeLongStage() throws -> HarnessSearchStage {
    try makeStage(
      DesignSceneFixtures.harnessSearchSource(reply: DesignSceneFixtures.harnessSearchReplyHead))
  }

  func testEveryCountedMatchIsDrawnOnScreen() throws {
    let cases: [(model: HarnessStreamModel, needles: [String])] = [
      (DesignSceneFixtures.harnessWorkGroupModel(), ["Harness", "swift", "ステップ"]),
      (DesignSceneFixtures.harnessMarkdownTablesListsQuotesModel(), ["a", "の"]),
      (DesignSceneFixtures.harnessMarkdownHeadingsAndCodeModel(), ["let", "の"]),
      (DesignSceneFixtures.harnessHandoffStreamModel(), ["5", "s", "フッター"]),
      (DesignSceneFixtures.harnessRichStreamModel(), ["e", "の"]),
    ]
    for (model, needles) in cases {
      let stage = try makeStage(
        try XCTUnwrap(model.previewSource), size: NSSize(width: 920, height: 6_000))
      stage.stream.toggleExpandAllLogs()
      stage.settle()
      for needle in needles {
        stage.openSearch(typing: needle)
        XCTAssertFalse(stage.search.matches.isEmpty, "前提: 見本に「\(needle)」がある")
        for _ in stage.search.matches.indices {
          stage.search.step(.next)
          stage.window.contentView?.layoutSubtreeIfNeeded()
          let current = try XCTUnwrap(stage.search.current)
          let location = try XCTUnwrap(stage.currentMatchLocation, "「\(needle)」: \(current)")
          if let textView = location.view as? HarnessSelectableTextView {
            let layout = textView.harnessLayoutManager
            XCTAssertEqual(layout.currentSearchIndex, current.ordinal, "「\(needle)」: \(current)")
            XCTAssertTrue(
              layout.searchRanges.indices.contains(current.ordinal), "「\(needle)」: \(current)")
          }
        }
        stage.stream.closeSearch()
      }
    }
  }

  func testDiffNoticeIsNeitherCountedNorDrawnAsMatch() throws {
    let lines = (1...HarnessDiffBuilder.defaultMaxDisplayRows + 50).map { "let a\($0) = \($0)\n" }
    let stage = try makeStage(
      DesignSceneFixtures.harnessSearchDiffSource(
        path: "Sources/Request.swift", newText: lines.joined()),
      size: NSSize(width: 920, height: 6_000))
    stage.stream.toggleExpandAllLogs()
    stage.settle()
    stage.openSearch(typing: "省略")
    XCTAssertEqual(stage.search.bar.matchTotal, 0)
    let drawn = stage.views(NSView.self).compactMap { $0 as? any HarnessSearchTextLocating }
      .filter { $0.searchFragment != nil }.map(\.searchString)
    XCTAssertTrue(drawn.contains("Sources/Request.swift"), "前提: 差分が画面に出ている")
    XCTAssertEqual(drawn.filter { $0.contains("省略") }, [])
  }

  func testSearchableTextColorsCurrentAndOtherMatches() throws {
    let text = HarnessSearchableText(string: "swift build && swift test")
    let marked = try XCTUnwrap(
      text.marked(HarnessSearchHighlight(needle: "swift", currentOrdinal: 1)))
    let colored = marked.runs.compactMap { run in
      run.swiftUI.backgroundColor.map { (String(marked[run.range].characters), $0) }
    }
    XCTAssertEqual(colored.map(\.0), ["swift", "swift"])
    XCTAssertEqual(
      colored.map(\.1),
      [
        Color(nsColor: Theme.Color.editorFindMatch),
        Color(nsColor: Theme.Color.editorFindMatchCurrent),
      ])
    XCTAssertNil(text.marked(HarnessSearchHighlight(needle: "cargo", currentOrdinal: nil)))
  }

  func testCurrentMatchColorsTheEntireGraphemeSharedByTwoMatches() throws {
    let string = "e\u{0301}\u{0301}"
    let accent = "\u{0301}"
    XCTAssertEqual(
      HarnessStreamSearchIndex.ranges(of: accent, in: string),
      [NSRange(location: 1, length: 1), NSRange(location: 2, length: 1)])
    let text = HarnessSearchableText(string: string)
    for ordinal in 0...1 {
      let marked = try XCTUnwrap(
        text.marked(HarnessSearchHighlight(needle: accent, currentOrdinal: ordinal)))
      XCTAssertEqual(marked.runs.count, 1)
      XCTAssertEqual(
        marked.swiftUI.backgroundColor, Color(nsColor: Theme.Color.editorFindMatchCurrent))
      XCTAssertEqual(marked.swiftUI.foregroundColor, Color.theme.textPrimary)
    }
  }

  func testTypingKeepsPositionAndReturnRevealsHiddenMatchesInOrder() throws {
    let stage = try makeLongStage()
    stage.scrollToBottom()
    let before = try stage.scrollOffset()
    stage.openSearch(typing: DesignSceneFixtures.harnessSearchNeedle)
    XCTAssertEqual(try stage.scrollOffset(), before, accuracy: 0.5)
    XCTAssertEqual(stage.search.bar.matchTotal, 7)
    XCTAssertEqual(stage.search.bar.matchSelected, 7, "見えている位置から数える")

    for selected in 1...7 {
      deliverKeyDown(.specialKey(.carriageReturn), to: stage.window)
      stage.waitFor({ stage.search.bar.matchSelected == selected }, "\(selected) 番目へ進む")
      stage.awaitCurrentMatch("\(selected) 番目")
    }
    deliverKeyDown(.specialKey(.carriageReturn, .shift), to: stage.window)
    XCTAssertEqual(stage.search.bar.matchSelected, 6)
    stage.awaitCurrentMatch("⇧Enter で戻った先")
  }

  func testReturnRightAfterTypingRevealsFirstMatchWithoutSkipping() throws {
    let stage = try makeLongStage()
    XCTAssertTrue(stage.window.performKeyEquivalent(with: .specialKey(.upArrow, .command)))
    stage.settle()
    XCTAssertLessThanOrEqual(try stage.scrollOffset(), 1, "前提: 会話の先頭にいる")

    stage.pressFind()
    stage.type(DesignSceneFixtures.harnessSearchNeedle)
    XCTAssertFalse(stage.search.hasAnswer, "前提: 結果が届く前に押す")
    deliverKeyDown(.specialKey(.carriageReturn), to: stage.window)
    stage.awaitCurrentMatch("畳まれたログの中の最初")
    XCTAssertEqual(stage.search.bar.matchSelected, 1)
  }

  func testSessionSwitchSearchesShownConversationWithSameNeedle() throws {
    let stage = try makeStage(DesignSceneFixtures.harnessSearchTwoSessionsSource())
    stage.openSearch(typing: "対象")
    XCTAssertEqual(stage.search.bar.matchTotal, 3)
    deliverKeyDown(.specialKey(.carriageReturn, .shift), to: stage.window)
    stage.waitFor({ stage.search.bar.matchSelected == 3 }, "前提: 最後の一致を選ぶ")

    stage.stream.inspectSession("s2")
    stage.waitFor({ stage.search.bar.matchTotal == 2 }, "移った先の一致を数える")
    stage.awaitCurrentMatch("移った先の会話")
    XCTAssertEqual(stage.search.bar.needle, "対象")
    XCTAssertEqual(stage.search.bar.matchSelected, 1)
  }

  func testReturnRevealsMatchHiddenBehindSearchBar() throws {
    let stage = try makeLongStage()
    stage.openSearch(typing: DesignSceneFixtures.harnessSearchNeedle)
    let code = 3
    var offsetHidingCode: CGFloat = 0
    for selected in 1...code + 1 {
      deliverKeyDown(.specialKey(.carriageReturn), to: stage.window)
      stage.waitFor({ stage.search.bar.matchSelected == selected }, "\(selected) 番目へ進む")
      stage.awaitCurrentMatch("\(selected) 番目")
      if selected == code { offsetHidingCode = try stage.offsetPuttingCurrentMatchAtTop() }
    }
    try stage.scroll(to: offsetHidingCode)

    deliverKeyDown(.specialKey(.carriageReturn, .shift), to: stage.window)
    XCTAssertEqual(stage.search.bar.matchSelected, code)
    stage.awaitCurrentMatch("検索バーの裏にあったコード")
  }

  func testCurrentMatchSurvivesReplyGrowthAndCompletion() throws {
    let mention = "\n\n`sessionToken` の廃止は最後に行います。"
    let reply = DesignSceneFixtures.harnessSearchReplyHead + mention
    let stage = try makeStage(DesignSceneFixtures.harnessSearchSource(reply: reply))
    stage.openSearch(typing: DesignSceneFixtures.harnessSearchNeedle)
    deliverKeyDown(.specialKey(.carriageReturn, .shift), to: stage.window)
    stage.waitFor({ stage.search.bar.matchSelected == 8 }, "先頭の一致から応答中の回答の最後の一致へ戻る")
    stage.awaitCurrentMatch("応答中の回答")
    let landed = try stage.scrollOffset()

    let grown = reply + DesignSceneFixtures.harnessSearchReplyTail + mention
    stage.stream.previewSource = DesignSceneFixtures.harnessSearchSource(reply: grown)
    stage.stream.handleBodyChange(.hubEvent(.pendingChanged(sessionId: "s1")))
    stage.waitFor({ stage.search.bar.matchTotal == 9 }, "伸びた回答の一致を数える")
    stage.settle()
    XCTAssertEqual(stage.search.bar.matchSelected, 8)
    XCTAssertEqual(try stage.scrollOffset(), landed, accuracy: 0.5)

    let pending = try XCTUnwrap(stage.search.current)
    stage.show(DesignSceneFixtures.harnessSearchCompletedSource(reply: grown))
    stage.waitFor({ stage.search.current != pending }, "確定した回答の一致へ引き継ぐ")
    stage.settle()
    XCTAssertEqual(stage.search.bar.matchSelected, 8)
    XCTAssertEqual(stage.search.bar.matchTotal, 9)
    XCTAssertEqual(try stage.scrollOffset(), landed, accuracy: 0.5)
  }

  func testConversationUpdatesKeepSearchFieldFocus() throws {
    let stage = try makeLongStage()
    stage.openSearch(typing: "項目")
    stage.show(
      DesignSceneFixtures.harnessSearchSource(
        reply: DesignSceneFixtures.harnessSearchReplyHead,
        inquiries: [DesignSceneFixtures.harnessSamplePermissionInquiry()]))
    stage.waitFor({ stage.stream.focusCoordinator.dockFocusView != nil }, "確認カードが出る")
    stage.settle()
    XCTAssertEqual(stage.focus, .search)
    deliverKeyDown(.key("1", []), to: stage.window)
    XCTAssertEqual(stage.search.bar.needle, "項目1", "数字キーは検索欄に入る")

    var readOnly = DesignSceneFixtures.harnessSearchCompletedSource(
      reply: DesignSceneFixtures.harnessSearchReplyHead)
    readOnly.isLiveOverride = false
    stage.show(readOnly)
    XCTAssertFalse(stage.stream.canCompose, "前提: 入力できない会話")
    XCTAssertEqual(stage.focus, .search)
  }

  func testEscapeWithPendingInquiryLandsOnInquiryDock() throws {
    let stage = try makeLongStage()
    stage.openSearch(typing: "項目")
    stage.show(
      DesignSceneFixtures.harnessSearchSource(
        reply: DesignSceneFixtures.harnessSearchReplyHead,
        inquiries: [DesignSceneFixtures.harnessSamplePermissionInquiry()]))
    stage.waitFor({ stage.stream.focusCoordinator.dockFocusView != nil }, "確認カードが出る")
    XCTAssertEqual(stage.focus, .search, "前提: 焦点は検索欄にある")

    deliverKeyDown(.key("\u{1b}", []), to: stage.window)
    stage.settle()
    XCTAssertFalse(stage.search.isPresented)
    XCTAssertEqual(stage.focus, .dock)
  }

  func testSearchStaysClosedAcrossScreensWithoutConversation() throws {
    let conversation = DesignSceneFixtures.harnessSearchSource(
      reply: DesignSceneFixtures.harnessSearchReplyHead)
    let draft = try XCTUnwrap(DesignSceneFixtures.harnessDraftModel().previewSource)
    let stage = try makeStage(draft)
    XCTAssertTrue(stage.window.performKeyEquivalent(with: .key("f")))
    stage.show(conversation)
    XCTAssertFalse(stage.search.isPresented)
    XCTAssertEqual(stage.focus, .composer, "次の指示が検索欄に入らない")

    stage.openSearch(typing: "項目")
    stage.show(try XCTUnwrap(DesignSceneFixtures.harnessUnavailableModel().previewSource))
    stage.show(conversation)
    assertSearchIsCleared(stage)
  }

  func testFindAgainReturnsToFieldWithNeedleSelected() throws {
    let stage = try makeLongStage()
    stage.openSearch(typing: "項目")
    XCTAssertTrue(stage.window.makeFirstResponder(stage.host))
    stage.pressFind()
    deliverKeyDown(.key("1", []), to: stage.window)
    XCTAssertEqual(stage.search.bar.needle, "1")
  }

  func testEscapeClosesSearchAndLandsByFocus() throws {
    let stage = try makeLongStage()
    stage.openSearch(typing: DesignSceneFixtures.harnessSearchNeedle)
    XCTAssertTrue(hasColoredMatch(stage), "前提: 一致に色が付いている")
    deliverKeyDown(.key("\u{1b}", []), to: stage.window)
    stage.waitFor({ stage.focus == .composer }, "入力欄へ戻る")
    assertSearchIsCleared(stage)

    stage.openSearch(typing: "項目")
    XCTAssertTrue(stage.window.makeFirstResponder(stage.host))
    deliverKeyDown(.key("\u{1b}", []), to: stage.window)
    stage.settle()
    XCTAssertTrue(stage.window.firstResponder === stage.host)
    assertSearchIsCleared(stage)
  }

  private func assertSearchIsCleared(
    _ stage: HarnessSearchStage, file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertFalse(stage.search.isPresented, file: file, line: line)
    XCTAssertFalse(
      stage.stream.composer.isInterruptArmed, "閉じる操作を応答の中断に数えない", file: file, line: line)
    XCTAssertEqual(stage.search.bar.needle, "", file: file, line: line)
    XCTAssertNil(stage.search.bar.matchTotal, file: file, line: line)
    stage.settle()
    XCTAssertFalse(hasColoredMatch(stage), "一致の色が残っている", file: file, line: line)
  }

  private func hasColoredMatch(_ stage: HarnessSearchStage) -> Bool {
    stage.views(HarnessSelectableTextView.self).contains {
      !$0.harnessLayoutManager.searchRanges.isEmpty
    }
  }
}
