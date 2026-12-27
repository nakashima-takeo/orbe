import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessStreamSpacingTests {
  func testListPromotesUniformBlockGapsWhenAnyItemHasWideInnerBreak() {
    let paragraph = block("段落")
    let code = block("```\nlet x = 1\n```")
    let heading3 = block("### 見出し")
    let paragraphGap = gap(after: paragraph, before: paragraph)
    let textItem = listItem([paragraph])
    let tightGap = listItemTopGaps(of: bulletList(isTight: true, [textItem, textItem]))[1]

    let nestedTextEnding = listItem([
      paragraph,
      .list(bulletList(isTight: true, [textItem, textItem])),
    ])
    let planSample = HarnessMarkdownList(
      kind: .ordered(start: 1), isTight: true,
      items: [nestedTextEnding, listItem([paragraph, code]), textItem])
    XCTAssertEqual(
      listItemTopGaps(of: planSample), [0, tightGap, paragraphGap],
      "文＋詰めた入れ子 → 文＋コード → 文は 1→2 が詰めた間隔、2→3 が段落間になる")

    let nonTrailingChildFrame = listItem([
      paragraph,
      .list(bulletList(isTight: true, [listItem([paragraph, code]), textItem])),
    ])
    XCTAssertEqual(
      listItemTopGaps(of: bulletList(isTight: true, [nonTrailingChildFrame, textItem, textItem])),
      [0, paragraphGap, paragraphGap],
      "非末尾の子項目が枠で終わるリストを含むときは外側リスト全体を段落間に揃える")

    let looseNested = listItem([
      paragraph,
      .list(bulletList(isTight: false, [textItem, textItem])),
    ])
    XCTAssertEqual(
      listItemTopGaps(of: bulletList(isTight: true, [textItem, looseNested, textItem])),
      [0, paragraphGap, paragraphGap],
      "外側が詰めていても内側に間を空けた子リストがあるときは外側リスト全体を段落間に揃える")

    let wideItems = [
      listItem([paragraph, code, paragraph]),
      listItem([paragraph, paragraph]),
      listItem([paragraph, heading3]),
      listItem([paragraph, block("---")]),
      listItem([
        paragraph,
        .list(bulletList(isTight: true, [listItem([paragraph, code, paragraph])])),
      ]),
    ]
    for wideItem in wideItems {
      XCTAssertEqual(
        listItemTopGaps(of: bulletList(isTight: true, [textItem, wideItem])),
        [0, paragraphGap],
        "末尾項目であっても詰めた項目間を超える内部切れ目があればリスト全体を段落間に揃える")
      XCTAssertEqual(
        listItemTopGaps(of: bulletList(isTight: true, [wideItem, textItem, textItem])),
        [0, paragraphGap, paragraphGap],
        "詰めた項目間を超える内部切れ目を含むリストは全項目間を均一に段落間とする")
    }
  }

  func testStreamBottomPadPreservesStandardFloorAndCoversCopyOverhangAtHighZoom() {
    for percent in stride(from: 80, through: 180, by: 10) {
      XCTAssertEqual(
        HarnessStreamSpacing.bottomPad(textMetrics: HarnessTextMetrics(percent: percent)),
        Theme.Layout.harnessStreamPadBottom, accuracy: 0.001,
        "\(percent)% 以下は標準のストリーム末尾余白を保つ")
    }
    for percent in [190, 200] {
      let metrics = HarnessTextMetrics(percent: percent)
      XCTAssertEqual(
        HarnessStreamSpacing.bottomPad(textMetrics: metrics),
        metrics.length(Theme.Layout.harnessAssistantCopyOverhang), accuracy: 0.001,
        "\(percent)% は回答コピーボタンのはみ出し分を末尾余白に確保する")
    }
  }

  func testTurnJumpLandsOnTurnCardBodyAndVisibilityExcludesTopGap() throws {
    enableSwiftUIAccessibility()
    let filler = (0..<12).map { "長い本文の段落 \($0) です。" }.joined(separator: "\n\n")
    let entries: [HarnessEntry] = [
      human("ジャンプ元の発話"),
      .message(text: filler),
      human("ジャンプ先の発話"),
      .message(text: filler),
      human("最後の予備発話"),
      .message(text: filler),
    ]

    for percent in [100, 200] {
      let model = HarnessStreamModel.preview(
        screenMode: .stream(banner: nil),
        sessions: [DesignSceneFixtures.harnessLiveSession("s1", seq: 1, state: .idle)],
        entriesBySession: ["s1": entries])
      let window = mountStream(
        model, zoom: HarnessTextZoom(percent: percent), size: NSSize(width: 680, height: 360),
        reduceMotion: true, offscreen: true)
      defer { window.contentView = nil }

      let scrollView = try XCTUnwrap(
        allSubviews(NSScrollView.self, in: window.contentView).first {
          $0.enclosingScrollView == nil
        })
      let viewportTopY = scrollView.convert(scrollView.bounds, to: nil).maxY

      model.jumpToTurn(index: 1)
      pumpMain(
        until: {
          window.contentView?.layoutSubtreeIfNeeded()
          return model.sessionStates["s1"]?.scrollRequest == nil
            && self.userCardTopYIfPresent(of: "ジャンプ先の発話", in: window) != nil
        },
        timeout: 2.0,
        "\(percent)% ジャンプ先の発話カードが実体化される")
      for _ in 0..<4 { flush(window) }

      let cardTopY = try userCardTopY(of: "ジャンプ先の発話", in: window)
      XCTAssertEqual(
        viewportTopY - cardTopY, 0, accuracy: 4,
        "\(percent)% ターンジャンプは区切り余白を含めず発話カード本体の上端に着地する")
      if percent == 200 {
        try assertVisibilityExcludesSeparatorGap(
          in: model, cardTopY: cardTopY, scrollView: scrollView, window: window)
      }
    }
  }

  private func assertVisibilityExcludesSeparatorGap(
    in model: HarnessStreamModel,
    cardTopY: CGFloat,
    scrollView: NSScrollView,
    window: NSWindow
  ) throws {
    let previousAnswerId = model.displayedItems[1].id
    let turnId = model.displayedTurnAnchorIDs[1]
    let tracker = model.scrollTracker(for: "s1")
    let document = try XCTUnwrap(scrollView.documentView)
    let cardTopInDocument = document.convert(NSPoint(x: 0, y: cardTopY), from: nil).y
    let clipView = scrollView.contentView
    let viewportHeight = clipView.bounds.height

    let insideGapOnlyY = cardTopInDocument - viewportHeight - 30
    clipView.scroll(to: NSPoint(x: 0, y: max(0, insideGapOnlyY)))
    scrollView.reflectScrolledClipView(clipView)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return !tracker.visibleItemIDs.contains(turnId)
      },
      timeout: 1.5,
      "200% 区切り余白だけが画面下端に入った状態では次発話項目を可視にしない")

    let previousBodyExitedY = cardTopInDocument - 40
    clipView.scroll(to: NSPoint(x: 0, y: max(0, previousBodyExitedY)))
    scrollView.reflectScrolledClipView(clipView)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return !tracker.visibleItemIDs.contains(previousAnswerId)
          && tracker.visibleItemIDs.contains(turnId)
      },
      timeout: 1.5,
      "200% 前の回答の下余白だけが画面上端に残っても前の回答を可視にせず、次発話本体を可視にする")
  }
}
