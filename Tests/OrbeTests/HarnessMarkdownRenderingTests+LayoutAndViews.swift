import AppKit
import OrbeEditorCore
import SwiftUI
import XCTest

@testable import Orbe

/// ネイティブ表レイアウト（比例配分・water-filling・多列横スクロール）・独立行ホバー状態・
/// コードブロック／表／本文ビューのヘッドレス UI 契約を守る。
extension HarnessMarkdownRenderingTests {
  /// `HarnessMarkdownTableLayout.computeColumnWidths` の 3 モード（比例配分・日本語長文対応
  /// water-filling・多列横スクロール）および空／非正幅境界の不変条件を守る。
  func testTableColumnWidthsFollowProportionalWaterFillingAndScrollModes() {
    XCTAssertEqual(
      HarnessMarkdownTableLayout.computeColumnWidths(
        headerNaturals: [], columnNaturals: [], availableWidth: 600),
      [])

    // ① 自然幅和 <= 利用可能幅: 余剰幅を自然幅比で比例配分し全幅へ広げる。
    let proportional = HarnessMarkdownTableLayout.computeColumnWidths(
      headerNaturals: [80, 160], columnNaturals: [100, 200], availableWidth: 600)
    XCTAssertEqual(proportional.reduce(0, +), 600, accuracy: 0.01)
    XCTAssertEqual(proportional[0], 200, accuracy: 0.01)
    XCTAssertEqual(proportional[1], 400, accuracy: 0.01)

    // ② 最小幅和 <= 利用可能幅 < 自然幅和: 短い数値列（60pt）を潰さず自然幅のまま保ち、
    // 長文日本語列（600pt）だけを残余幅へ折り返す water-filling 配分。
    let waterFilled = HarnessMarkdownTableLayout.computeColumnWidths(
      headerNaturals: [60, 120, 80],
      columnNaturals: [60, 600, 90],
      availableWidth: 400)
    XCTAssertEqual(waterFilled.reduce(0, +), 400, accuracy: 0.01)
    XCTAssertEqual(waterFilled[0], 60, accuracy: 0.01, "短い数値列が不当に縮まない")
    XCTAssertEqual(waterFilled[2], 90, accuracy: 0.01, "自然幅が収まる列は自然幅を満たす")
    XCTAssertEqual(waterFilled[1], 250, accuracy: 0.01, "長文列が残余幅を受けて折り返す")

    // ③ 最小幅和 > 利用可能幅（多列）: 各列上限 280pt で切り、全幅が利用可能幅を超えて横スクロールへ回す。
    let manyHeaders = Array(repeating: CGFloat(120), count: 6)
    let manyNaturals: [CGFloat] = [120, 420, 150, 500, 110, 320]
    let scrolled = HarnessMarkdownTableLayout.computeColumnWidths(
      headerNaturals: manyHeaders, columnNaturals: manyNaturals, availableWidth: 400)
    XCTAssertGreaterThan(scrolled.reduce(0, +), 400, "多列時は利用可能幅を超え横スクロールになる")
    for width in scrolled {
      XCTAssertLessThanOrEqual(width, Theme.Layout.harnessMdTableScrollColMax + 0.001)
    }
    XCTAssertEqual(scrolled[1], Theme.Layout.harnessMdTableScrollColMax, accuracy: 0.01)
    XCTAssertEqual(scrolled[4], 110, accuracy: 0.01)

    // 非正の利用可能幅でもクラッシュせず正の列幅を返す。
    let nonPositive = HarnessMarkdownTableLayout.computeColumnWidths(
      headerNaturals: [80], columnNaturals: [120], availableWidth: 0)
    XCTAssertEqual(nonPositive.count, 1)
    XCTAssertGreaterThan(nonPositive[0], 0)
  }

  /// `HarnessTableHoverState` は同一行内のセル間移動で `enter`/`exit` が交差してもホバー行を失わず、
  /// 別行への移動と `clear()` で正確に遷移する。
  func testTableHoverStateSurvivesCrossedSameRowCellTransitionsAndClears() {
    let state = HarnessTableHoverState()
    XCTAssertNil(state.hoveredRow)

    state.setHovering(true, row: 0, column: 0)
    XCTAssertEqual(state.hoveredRow, 0)

    // 同一行内で次セルの enter が先に届いてから前セルの exit が届いてもホバーが消えない。
    state.setHovering(true, row: 0, column: 1)
    state.setHovering(false, row: 0, column: 0)
    XCTAssertEqual(state.hoveredRow, 0, "同一行セル移動の enter/exit 交差でホバーが抜けない")

    // 別行へ移る交差順でも新しい行が優先される。
    state.setHovering(true, row: 1, column: 0)
    XCTAssertEqual(state.hoveredRow, 1)
    state.setHovering(false, row: 0, column: 1)
    XCTAssertEqual(state.hoveredRow, 1)

    state.setHovering(false, row: 1, column: 0)
    XCTAssertNil(state.hoveredRow)

    state.setHovering(true, row: 2, column: 1)
    state.clear()
    XCTAssertNil(state.hoveredRow, "ビュー離脱時の clear() でホバーが確実に解放される")
  }

  /// コードブロックビューは言語ありで常設コピーボタンを出して `AppPasteboard` へ原文コピー＆
  /// 状態切替・コード変化リセットを行い、言語なしの非ホバー時もアクセシビリティ経由でコピーできる。
  /// 64KB 超・ストリーミング時は確定キャッシュへ格納しない。
  func testCodeBlockViewCopyButtonHeaderVisibilityAndHighlightBoundaries() throws {
    enableSwiftUIAccessibility()
    let en = LocalizationStore(language: .en)
    let store = makeHighlightStore()
    let window = holdUntilTestEnds(
      OrbeWindowFake(
        contentRect: NSRect(x: 0, y: 0, width: 640, height: 240),
        styleMask: [.borderless], backing: .buffered, defer: false))
    let hosting = NSHostingView(
      rootView: HarnessMarkdownCodeBlockView(
        language: "swift", code: "let value = 42", highlightStore: store,
        isStreamingTail: false, isStaticPreview: true
      )
      .frame(width: 640)
      .environment(\.localization, en))
    window.contentView = hosting
    defer { window.contentView = nil }

    let setRoot: (String?, String, Bool, Bool) -> Void = { lang, code, isStreaming, isStatic in
      hosting.rootView = HarnessMarkdownCodeBlockView(
        language: lang, code: code, highlightStore: store,
        isStreamingTail: isStreaming, isStaticPreview: isStatic
      )
      .frame(width: 640)
      .environment(\.localization, en)
    }

    try assertCodeBlockCopyHeaderAndReset(window: window, store: store, setRoot: setRoot)
    assertCodeBlockHighlightSkipBoundaries(window: window, store: store, setRoot: setRoot)
  }

  /// 表ビューの収まる幅／多列横スクロール分岐と、全ブロック要素＋空キャレットを含む
  /// `HarnessMarkdownView` の有限レイアウトおよびインラインコード選択テキスト純度を守る。
  func testTableViewHorizontalScrollAndMarkdownViewFullRenderTextPurity() throws {
    enableSwiftUIAccessibility()
    let store = makeHighlightStore()
    let window = holdUntilTestEnds(
      OrbeWindowFake(
        contentRect: NSRect(x: 0, y: 0, width: 360, height: 600),
        styleMask: [.borderless], backing: .buffered, defer: false))
    defer { window.contentView = nil }

    try assertTableViewCompactAndWideScrollWidths(in: window)
    try assertFullMarkdownViewTextPurityAndEmptyCaret(in: window, store: store)
  }

  // MARK: - View Test Helpers

  private func assertCodeBlockCopyHeaderAndReset(
    window: NSWindow,
    store: HarnessCodeHighlightStore,
    setRoot: (String?, String, Bool, Bool) -> Void
  ) throws {
    let initialCode = "let value = 42"
    let nodes = try accessibilityNodes(in: window)
    XCTAssertTrue(try accessibilityStaticTexts(in: window).contains("swift"))
    let copyButton = try XCTUnwrap(findButton(titled: "Copy", in: nodes), "言語ありでは常設コピーボタンがある")
    XCTAssertNotNil(
      store.cachedSpans(language: "swift", code: initialCode),
      "静止プレビューは 64KB 以下のコードを同期解決し確定キャッシュへ入れる")

    XCTAssertTrue(copyButton.performPress())
    XCTAssertEqual(
      AppPasteboard.current.string(forType: .string), initialCode,
      "コピーボタン押下で隔離ペーストボードへ原文が書き込まれる")
    XCTAssertNotNil(
      findButton(titled: "Copied", in: try accessibilityNodes(in: window)),
      "押下直後は Copied へ切り替わる")

    // code が変化するとコピー済み表示が即座に Copy へ戻る。
    setRoot("swift", "let next = 99", false, true)
    XCTAssertNotNil(
      findButton(titled: "Copy", in: try accessibilityNodes(in: window)),
      "コード変化で Copy へ即戻る")

    // 言語指定なしの非ホバー時でもアクセシビリティ経由でコピーボタンへ到達・実行できる。
    setRoot(nil, "plain", false, true)
    let floatingButton = try XCTUnwrap(
      findButton(titled: "Copy", in: try accessibilityNodes(in: window)),
      "言語なしの非ホバー時でもアクセシビリティ要素としてコピーボタンへ到達できる")
    XCTAssertTrue(floatingButton.performPress())
    XCTAssertEqual(
      AppPasteboard.current.string(forType: .string), "plain",
      "言語なしのコピーボタン押下でも原文がペーストボードへ書き込まれる")
  }

  private func assertCodeBlockHighlightSkipBoundaries(
    window: NSWindow,
    store: HarnessCodeHighlightStore,
    setRoot: (String?, String, Bool, Bool) -> Void
  ) {
    let hugeCode = String(repeating: "a", count: LanguageRegistry.defaultHighlightMaxBytes + 1)
    setRoot("swift", hugeCode, false, true)
    flush(window)
    XCTAssertNil(store.cachedSpans(language: "swift", code: hugeCode), "64KB 超は彩色を省略する")

    let streamingCode = "let streamingOnly = 7"
    setRoot("swift", streamingCode, true, false)
    flush(window)
    XCTAssertNil(
      store.cachedSpans(language: "swift", code: streamingCode),
      "ストリーミング末尾は確定キャッシュを汚染しない")
  }

  private func assertTableViewCompactAndWideScrollWidths(in window: NSWindow) throws {
    let compactTable = HarnessMarkdownTable(
      alignments: [.leading, .trailing],
      headers: [[HarnessMarkdownInlineRun("項目")], [HarnessMarkdownInlineRun("値")]],
      rows: [[[HarnessMarkdownInlineRun("A")], [HarnessMarkdownInlineRun("10")]]])
    let tableHost = NSHostingView(
      rootView: HarnessMarkdownTableView(table: compactTable).frame(width: 360))
    window.contentView = tableHost
    flush(window)
    let compactDocWidth = try XCTUnwrap(findHorizontalScrollDocumentWidth(in: tableHost))
    XCTAssertLessThanOrEqual(compactDocWidth, 361, "収まる 2 列表は横スクロール幅へ溢れない")

    let wideColumns = (1...6).map { [HarnessMarkdownInlineRun("列見出し\($0)")] }
    let wideRow = (1...6).map { [HarnessMarkdownInlineRun("長めのセル内容データ_\($0)")] }
    let wideTable = HarnessMarkdownTable(
      alignments: Array(repeating: .leading, count: 6),
      headers: wideColumns,
      rows: [wideRow])
    tableHost.rootView = HarnessMarkdownTableView(table: wideTable).frame(width: 360)
    flush(window)
    let wideDocWidth = try XCTUnwrap(findHorizontalScrollDocumentWidth(in: tableHost))
    XCTAssertGreaterThan(wideDocWidth, 360, "最小幅和が溢れる多列表はブロック内横スクロールへ広がる")
  }

  private func assertFullMarkdownViewTextPurityAndEmptyCaret(
    in window: NSWindow,
    store: HarnessCodeHighlightStore
  ) throws {
    let fullMarkdown = """
      # タイトル

      段落の `alpha` と `beta` と [`gamma`](https://example.com)

      ```swift
      let ok = true
      ```

      | 指標 | 件数 |
      | :--- | ---: |
      | 合格 | 12 |

      3. 三番目
      4. 四番目

      - [ ] 未完了
      - [x] 完了

      > 引用の本文

      ---
      """
    let mdHost = NSHostingView(
      rootView: HarnessMarkdownView(
        blocks: HarnessMarkdown.blocks(fullMarkdown),
        highlightStore: store, showsStreamingCaret: true, isStaticPreview: true
      )
      .frame(width: 520))
    window.contentView = mdHost
    flush(window)
    XCTAssertGreaterThan(mdHost.fittingSize.height, 0)

    let texts = try accessibilityStaticTexts(in: window)
    let joined = texts.joined(separator: "\n")
    XCTAssertTrue(
      joined.contains("段落の alpha と beta と gamma"),
      "インラインコード文字列にゴミが混入しない: \(joined)")
    XCTAssertFalse(joined.contains("\u{200A}"), "ヘアスペースを混入しない")
    XCTAssertFalse(joined.contains("\u{200B}"), "ゼロ幅スペースを混入しない")
    XCTAssertTrue(texts.contains("3."), "番号付きリストの開始番号が出力される")
    XCTAssertTrue(joined.contains("合格"))

    mdHost.rootView = HarnessMarkdownView(
      blocks: [], highlightStore: store, showsStreamingCaret: true, isStaticPreview: true
    )
    .frame(width: 520)
    flush(window)
    XCTAssertGreaterThan(mdHost.fittingSize.height, 0)
  }

  private func findHorizontalScrollDocumentWidth(in root: NSView) -> CGFloat? {
    var queue: [NSView] = [root]
    while !queue.isEmpty {
      let view = queue.removeFirst()
      if let scroll = view as? NSScrollView, let document = scroll.documentView {
        return document.bounds.width
      }
      queue.append(contentsOf: view.subviews)
    }
    return nil
  }
}
