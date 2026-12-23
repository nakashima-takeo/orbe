import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// ハーネスの会話内検索（`⌘F`）を守る。
///
/// 壊れると何が起きるか。件数に数えた一致に色が付かず、`Enter` で移っても何も見えないか、最初の一致を飛ばす。語を打つだけで
/// 会話がスクロールしたり、省略された行が広がったりする。回答が伸びるたびに選んでいた一致が変わる。
/// 別のセッションへ移ると、前のセッションの件数と位置が残る。検索の
/// 途中に確認カードが届くと、打っていた文字がカードの操作になる。閉じるつもりの `Esc` が応答の中断に数えられる。閉じた後も一致の
/// 色が残る。長い回答の末尾を読みながら探すと、`Enter` で回答の冒頭へ飛ぶ。`⌘F` に続けて打った文字が、検索欄に入らずに
/// 消えたり、確認カードへの回答や次の指示になったりする。検索で開いた詳細が、作業が進むと畳まれる。
/// ドラフトで押した `⌘F` のせいで、会話が始まると次の指示が検索欄に入る。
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

  /// 数えた一致には、必ずその語を描いているビューがあり、選んだ一致が現在の一致として塗られる（一覧と画面の対応）。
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

  /// 差分の省略の案内は、押すとファイルが開くが会話の文字列ではないので、数えず、塗りもしない。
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

  /// SwiftUI の `Text` で描く文字列では、現在の一致とほかの一致を別の色で塗る。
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

  /// 語を打つだけでは会話を動かさず、`Enter` は折りたたみと横スクロールの先にある一致まで順に見せ、末尾から先頭へ循環する。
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

  /// 語を打った直後の `Enter` は、結果を待ってから、見えていない最初の一致を飛ばさずに見せる。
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

  /// 別のセッションへ移ると、移った先の会話を同じ語で照合し直し、その会話の見えている一致を選ぶ。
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

  /// `⇧Enter` の行き先が検索バーの裏に入る位置にあるときは、会話を動かしてバーの下に見せる。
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

  /// 応答中の回答の 2 つ目の一致を選んでいるとき、回答が伸びても確定しても、選んだ一致と会話の位置を保つ。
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

  /// 検索欄に打っている途中で、確認カードが届いても、入力できない会話が更新されても、焦点と打鍵は検索欄に残る。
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

  /// 検索中に届いた確認カードへは、検索欄の `Esc` で移れる。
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

  /// 会話の無い画面で押した `⌘F` は、後で始まった会話に検索バーを出さない。検索中に会話から離れたら、戻っても検索は閉じたままにする。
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

  /// 検索バーを出したまま会話へ焦点を移した後の `⌘F` は、検索欄へ戻り、次に打つ文字で語を置き換える。
  func testFindAgainReturnsToFieldWithNeedleSelected() throws {
    let stage = try makeLongStage()
    stage.openSearch(typing: "項目")
    XCTAssertTrue(stage.window.makeFirstResponder(stage.host))
    stage.pressFind()
    deliverKeyDown(.key("1", []), to: stage.window)
    XCTAssertEqual(stage.search.bar.needle, "1")
  }

  /// `Esc` は、検索欄では入力欄へ戻り、本文では焦点を動かさずに閉じる。どちらも語・件数・色を捨てる。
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

  /// 回答・コード・表・差分の文字に、検索の一致の色が付いているか。
  private func hasColoredMatch(_ stage: HarnessSearchStage) -> Bool {
    stage.views(HarnessSelectableTextView.self).contains {
      !$0.harnessLayoutManager.searchRanges.isEmpty
    }
  }
}
