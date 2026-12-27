import AppKit
import SwiftUI
import XCTest

@testable import Orbe

extension HarnessStreamSpacingTests {
  func testRenderedVisualGapsPreserveHierarchyAndRatioAcrossAllTextSizes() throws {
    enableSwiftUIAccessibility()
    let zoom = HarnessTextZoom(percent: 80)
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      sessions: [DesignSceneFixtures.harnessLiveSession("s1", seq: 1, state: .idle)],
      entriesBySession: [
        "s1": [
          human("最初の依頼"),
          .message(text: Self.hierarchyMarkdown),
          human("段落の後の発話"),
          .message(text: "```\ncode_before_turn\n```"),
          human("コードの後の発話"),
        ]
      ])
    let window = mountStream(model, zoom: zoom, size: NSSize(width: 680, height: 5_400))
    defer { window.contentView = nil }

    for percent in stride(from: 80, through: 200, by: 10) {
      while zoom.percent < percent { zoom.adjust(.increase) }
      flush(window)
      try assertRenderedHierarchyAndRatio(in: window, percent: percent)
      try assertPreSnapTightMargins(in: window, percent: percent)
    }
  }

  func testStreamViewWiringAppliesTopGapsWithoutLeakingCopyOverhangHeight() throws {
    enableSwiftUIAccessibility()
    for percent in [100, 200] {
      let markdown = "本文段落\n\n```\nlet a = 1\n```"
      let blocks = HarnessMarkdown.blocks(markdown)
      let store = HarnessCodeHighlightStore()
      let wrapped = measureHeight(
        HarnessAssistantMessageView(
          blocks: blocks, copySource: markdown, highlightStore: store,
          showsStreamingCaret: false, isStaticPreview: true),
        percent: percent)
      let streaming = measureHeight(
        HarnessAssistantMessageView(
          blocks: blocks, copySource: nil, highlightStore: store,
          showsStreamingCaret: true, isStaticPreview: true),
        percent: percent)
      let bare = measureHeight(
        HarnessMarkdownView(blocks: blocks, highlightStore: store, isStaticPreview: true)
          .padding(.horizontal, Theme.Layout.harnessStreamBodyInset),
        percent: percent)
      XCTAssertEqual(
        wrapped, bare, accuracy: 0.5,
        "\(percent)% コピーボタンのはみ出しで回答の高さが増えない")
      XCTAssertEqual(
        streaming, bare, accuracy: 0.5,
        "\(percent)% 生成中回答も余分なはみ出しを持たず素の Markdown と同じ高さ")
    }

    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      sessions: [DesignSceneFixtures.harnessLiveSession("s1", seq: 1, state: .idle)],
      entriesBySession: [
        "s1": [
          human("発話1"),
          .message(text: "段落の回答"),
          human("通常発話"),
          .message(text: "境界線前の回答"),
          handoffEntry(),
          human("境界線後発話"),
          workTool("w1"),
          modelLog(),
          .deadlock(waitingChildren: ["s2"]),
        ]
      ])
    let window = mountStream(
      model, zoom: HarnessTextZoom(), size: NSSize(width: 680, height: 2_000))
    defer { window.contentView = nil }

    let normalTurnGap =
      try emBottomY(of: "段落の回答", in: window) - (try userCardTopY(of: "通常発話", in: window))
    let handoffBottom = try handoffRowBottomY(in: window)
    let handoffTurnGap = handoffBottom - (try userCardTopY(of: "境界線後発話", in: window))
    XCTAssertLessThan(handoffTurnGap, normalTurnGap, "境界線直後の発話は通常の発話より境界線に近い")

    let workTop = try rowCenterY(matching: "run w1", in: window)
    let modelCenter = try rowCenterY(matching: "claude-opus-4-6", in: window)
    let deadlockCenter = try rowCenterY(matching: "s2", in: window)
    XCTAssertGreaterThan(
      modelCenter - deadlockCenter, (workTop - modelCenter) + 1,
      "背景色付きログ行の前は通常の行どうしより離れる")
  }

  private static let hierarchyMarkdown = """
    行間を測る1行目
    行間を測る2行目

    1つ目の本文段落

    2つ目の本文段落

    - 詰めた項目1
    - 詰めた項目2

    1. 枠で終わる項目1
       ```
       code_in_list
       ```
    2. 枠で終わる項目2

    - 間を空けた項目1の段落1

      間を空けた項目1の段落2

    - 間を空けた項目2

    H4の前の段落

    #### H4段落後

    H5の前の段落

    ##### H5段落後

    H6の前の段落

    ###### H6段落後

    ```
    code_before_h3
    ```

    ### H3コード後

    H3の後の段落

    ### H3段落後

    ```
    code_before_h2
    ```

    ## H2コード後

    H2の後の段落

    ## H2段落後

    ```
    code_before_h1
    ```

    # H1コード後

    H1の後の段落

    # H1段落後

    末尾の本文段落
    """

  private func assertRenderedHierarchyAndRatio(in window: NSWindow, percent: Int) throws {
    let lineGap = try wrappedLineGap(of: "行間を測る1行目", in: window)
    let tightListGap = try textGap(from: "詰めた項目1", to: "詰めた項目2", in: window)
    let paragraphGap = try textGap(from: "1つ目の本文段落", to: "2つ目の本文段落", in: window)
    let listInnerParaGap = try textGap(from: "間を空けた項目1の段落1", to: "間を空けた項目1の段落2", in: window)
    let looseListGap = try textGap(from: "間を空けた項目1の段落2", to: "間を空けた項目2", in: window)
    let frameEndingListGap =
      try codeFrameBottomY(containing: "code_in_list", in: window)
      - (try emTopY(of: "枠で終わる項目2", in: window))

    let h4AfterPara = try textGap(from: "H4の前の段落", to: "H4段落後", in: window)
    let h5AfterPara = try textGap(from: "H5の前の段落", to: "H5段落後", in: window)
    let h6AfterPara = try textGap(from: "H6の前の段落", to: "H6段落後", in: window)
    let h3AfterCode =
      try codeFrameBottomY(containing: "code_before_h3", in: window)
      - (try emTopY(of: "H3コード後", in: window))
    let h3AfterPara = try textGap(from: "H3の後の段落", to: "H3段落後", in: window)
    let h2AfterCode =
      try codeFrameBottomY(containing: "code_before_h2", in: window)
      - (try emTopY(of: "H2コード後", in: window))
    let h2AfterPara = try textGap(from: "H2の後の段落", to: "H2段落後", in: window)
    let h1AfterPara = try textGap(from: "H1の後の段落", to: "H1段落後", in: window)
    let turnAfterPara =
      try emBottomY(of: "末尾の本文段落", in: window)
      - (try userCardTopY(of: "段落の後の発話", in: window))
    let turnAfterCode =
      try codeFrameBottomY(containing: "code_before_turn", in: window)
      - (try userCardTopY(of: "コードの後の発話", in: window))

    let tag = "\(percent)%"
    XCTAssertLessThan(lineGap, tightListGap, "\(tag) 行間 < 詰めた箇条書き")
    XCTAssertLessThan(tightListGap, paragraphGap, "\(tag) 詰めた箇条書き < 段落間")
    XCTAssertLessThan(listInnerParaGap, looseListGap, "\(tag) 項目内の段落間 < 間を空けた項目間")
    XCTAssertEqual(looseListGap, paragraphGap, accuracy: 1.0, "\(tag) 間を空けた項目間 == 段落間")
    XCTAssertGreaterThan(frameEndingListGap, tightListGap, "\(tag) 枠で終わる項目は後ろを広げる")

    XCTAssertLessThan(paragraphGap, h4AfterPara, "\(tag) 段落間 < H4(段落後)")
    XCTAssertLessThan(paragraphGap, h5AfterPara, "\(tag) 段落間 < H5(段落後)")
    XCTAssertLessThan(paragraphGap, h6AfterPara, "\(tag) 段落間 < H6(段落後)")
    XCTAssertLessThan(paragraphGap, h3AfterCode, "\(tag) 段落間 < H3(コード後)")
    XCTAssertLessThan(looseListGap, h3AfterCode, "\(tag) 間を空けた項目間 < H3(コード後)")
    XCTAssertLessThan(h3AfterPara, h2AfterCode, "\(tag) H3(段落後) < H2(コード後)")
    XCTAssertLessThan(h2AfterPara, turnAfterCode, "\(tag) H2(段落後) < 発話(コード後)")
    XCTAssertLessThan(h1AfterPara, turnAfterCode, "\(tag) H1(段落後) < 発話(コード後)")
    XCTAssertLessThan(turnAfterCode, turnAfterPara, "\(tag) 発話(コード後) < 発話(段落後)")

    let ratio = paragraphGap / lineGap
    XCTAssertGreaterThanOrEqual(ratio, 3.5, "\(tag) 段落間/行間比の下限: \(ratio)")
    XCTAssertLessThanOrEqual(ratio, 4.5, "\(tag) 段落間/行間比の上限: \(ratio)")
  }

  private func assertPreSnapTightMargins(in window: NSWindow, percent: Int) throws {
    let metrics = HarnessTextMetrics(percent: percent)
    let paragraph = HarnessMarkdown.blocks("段落")[0]
    let code = HarnessMarkdown.blocks("```\ncode\n```")[0]

    let paraLeading = try singleLineLeading(of: "1つ目の本文段落", in: window)
    let paragraphGap =
      paraLeading.bottom
      + HarnessMarkdownSpacing.gap(
        after: paragraph, before: paragraph, inListItem: false, textMetrics: metrics)
      + paraLeading.top

    let headingChecks: [(level: Int, needle: String)] = [
      (4, "H4段落後"), (5, "H5段落後"), (6, "H6段落後"),
    ]
    let tag = "\(percent)%"
    for check in headingChecks {
      let heading = HarnessMarkdown.blocks("\(String(repeating: "#", count: check.level)) H")[0]
      let headingTop = try singleLineLeading(of: check.needle, in: window).top
      let afterCode =
        HarnessMarkdownSpacing.gap(
          after: code, before: heading, inListItem: false, textMetrics: metrics) + headingTop
      XCTAssertLessThan(
        paragraphGap, afterCode, "\(tag) スナップ前 ceil 実測: 段落間 < H\(check.level)(コード後)")
    }

    let h2 = HarnessMarkdown.blocks("## H2")[0]
    let h1 = HarnessMarkdown.blocks("# H1")[0]
    let h2AfterPara =
      paraLeading.bottom
      + HarnessMarkdownSpacing.gap(
        after: paragraph, before: h2, inListItem: false, textMetrics: metrics)
      + (try singleLineLeading(of: "H2段落後", in: window).top)
    let h1AfterCode =
      HarnessMarkdownSpacing.gap(
        after: code, before: h1, inListItem: false, textMetrics: metrics)
      + (try singleLineLeading(of: "H1コード後", in: window).top)
    XCTAssertLessThan(h2AfterPara, h1AfterCode, "\(tag) スナップ前 ceil 実測: H2(段落後) < H1(コード後)")
  }

  private func singleLineLeading(of needle: String, in window: NSWindow) throws -> (
    top: CGFloat, bottom: CGFloat
  ) {
    let view = try textView(containing: needle, in: window)
    let container = try XCTUnwrap(view.textContainer)
    let layout = view.harnessLayoutManager
    layout.ensureLayout(for: container)
    let line = layout.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
    let fontSize = view.configuredBaseFont.pointSize
    let top = line.midY - fontSize / 2
    let bottom = view.logicalBounds.height - (line.midY + fontSize / 2)
    return (top: top, bottom: bottom)
  }

  private func textGap(from upper: String, to lower: String, in window: NSWindow) throws -> CGFloat
  {
    try emBottomY(of: upper, in: window) - (try emTopY(of: lower, in: window))
  }

  private func measureHeight(_ view: some View, percent: Int) -> CGFloat {
    NSHostingView(
      rootView:
        view
        .environment(\.harnessTextMetrics, HarnessTextMetrics(percent: percent))
        .environment(\.localization, LocalizationStore(language: .ja))
        .frame(width: 600)
    ).fittingSize.height
  }

  func mountStream(
    _ model: HarnessStreamModel, zoom: HarnessTextZoom, size: NSSize,
    reduceMotion: Bool = false, offscreen: Bool = false
  ) -> OrbeWindowFake {
    let window = holdUntilTestEnds(
      OrbeWindowFake(
        contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
        backing: .buffered, defer: false))
    window.contentView = NSHostingView(
      rootView: ObservedSessionStreamHost(model: model)
        .frame(width: size.width, height: size.height)
        .environment(\.localization, LocalizationStore(language: .ja))
        .environment(\.chromeFontResolver, ChromeFontResolver())
        .environment(\.harnessTextZoom, zoom)
        .environment(\._accessibilityReduceMotion, reduceMotion))
    if offscreen { placeOffscreen(window) }
    flush(window)
    return window
  }

  private func textView(containing needle: String, in window: NSWindow) throws
    -> HarnessSelectableTextView
  {
    try XCTUnwrap(
      allSubviews(HarnessSelectableTextView.self, in: window.contentView).first {
        $0.string.contains(needle)
      }, "テキストビューが見つからない: \(needle)")
  }

  private func wrappedLineGap(of needle: String, in window: NSWindow) throws -> CGFloat {
    let view = try textView(containing: needle, in: window)
    let layout = view.harnessLayoutManager
    layout.ensureLayout(for: try XCTUnwrap(view.textContainer))
    var firstRange = NSRange()
    let firstLine = layout.lineFragmentRect(forGlyphAt: 0, effectiveRange: &firstRange)
    let secondLine = layout.lineFragmentRect(
      forGlyphAt: NSMaxRange(firstRange), effectiveRange: nil)
    return secondLine.midY - firstLine.midY - view.configuredBaseFont.pointSize
  }

  private func emTopY(of needle: String, in window: NSWindow) throws -> CGFloat {
    try emEdgeY(of: needle, atEnd: false, in: window)
  }

  private func emBottomY(of needle: String, in window: NSWindow) throws -> CGFloat {
    try emEdgeY(of: needle, atEnd: true, in: window)
  }

  private func emEdgeY(of needle: String, atEnd: Bool, in window: NSWindow) throws -> CGFloat {
    let view = try textView(containing: needle, in: window)
    let container = try XCTUnwrap(view.textContainer)
    let layout = view.harnessLayoutManager
    layout.ensureLayout(for: container)
    let glyph = atEnd ? max(0, layout.numberOfGlyphs - 1) : 0
    let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
    let half = view.configuredBaseFont.pointSize / 2
    let localY = view.textContainerOrigin.y + line.midY + (atEnd ? half : -half)
    return view.convert(NSPoint(x: 0, y: localY), to: nil).y
  }

  private func codeFrameBottomY(containing needle: String, in window: NSWindow) throws -> CGFloat {
    let view = try textView(containing: needle, in: window)
    let scroll = try XCTUnwrap(view.enclosingScrollView)
    return scroll.convert(scroll.bounds, to: nil).minY
  }

  func userCardTopYIfPresent(of text: String, in window: NSWindow) -> CGFloat? {
    guard let nodes = try? accessibilityNodes(in: window),
      let label = nodes.first(where: {
        $0.role == .staticText && ($0.stringValue == text || $0.title == text)
      })
    else { return nil }
    return window.convertFromScreen(label.frame).maxY + Theme.Layout.harnessUserCardPadY
  }

  func userCardTopY(of text: String, in window: NSWindow) throws -> CGFloat {
    try XCTUnwrap(userCardTopYIfPresent(of: text, in: window), "発話テキストが見つからない: \(text)")
  }

  private func handoffRowBottomY(in window: NSWindow) throws -> CGFloat {
    let nodes = try accessibilityNodes(in: window)
    let button = try XCTUnwrap(
      nodes.first {
        $0.role == .button
          && ([$0.label, $0.title].compactMap { $0 }.joined(separator: " ").contains("gpt-5.4"))
      }, "境界線のボタンが見つからない")
    return window.convertFromScreen(button.frame).minY
  }

  private func rowCenterY(matching needle: String, in window: NSWindow) throws -> CGFloat {
    let nodes = try accessibilityNodes(in: window)
    let node = try XCTUnwrap(
      nodes.first {
        let text = [$0.stringValue, $0.label, $0.title].compactMap { $0 }.joined(separator: " ")
        return text.contains(needle) && ($0.role == .staticText || $0.role == .button)
      }, "行が見つからない: \(needle)")
    return window.convertFromScreen(node.frame).midY
  }

  func allSubviews<V: NSView>(_ type: V.Type, in root: NSView?) -> [V] {
    guard let root else { return [] }
    return ([root as? V].compactMap { $0 })
      + root.subviews.flatMap { allSubviews(type, in: $0) }
  }
}
