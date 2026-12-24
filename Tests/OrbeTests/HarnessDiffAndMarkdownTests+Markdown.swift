import Foundation
import XCTest

@testable import Orbe

/// `HarnessMarkdown` の構造化 GFM 変換・表サイズ上限フォールバック・タスクリスト判定・
/// 安全契約（リンク・画像・HTML コメント・コード言語無害化・インラインコード境界）・
/// タスクリスト内脚注保護・入れ子深さ有界化を守る。
extension HarnessDiffAndMarkdownTests {
  /// 見出し H1〜H6（空見出し除外）・GFM 表（列揃えと列数正規化）・番号付き／タイト／ルーズ／
  /// タスクリスト（本文内 `[x]` 誤判定補正含む）・水平線・インライン装飾重ね掛け・改行正規化を
  /// 構造化ツリーへ変換する。
  func testHarnessMarkdownBuildsStructuredElementsAndSkipsEmptyHeadings() throws {
    assertHeadingsAndEmptyHeadingExclusion()
    try assertTableAlignmentsAndColumnPadding()
    try assertListsTightLooseAndTasks()
    try assertTaskListIgnoresCheckboxLiteralsInBody()
    assertInlineStylesLineBreaksAndThematicBreak()
  }

  /// 表の列数上限（32）と描画セル総数上限（1,000）の厳密境界を守り、超過時のみ原文を
  /// 言語なしコードブロックへフォールバックする（列欠け行のパディング分・段落直後・引用内を含む）。
  func testHarnessMarkdownCapsTableColumnsAndCellsWithRawFallback() throws {
    try assertTableColumnAndCellBoundaries()
    assertTableOverflowRawTextInParagraphAndBlockQuoteContext()
  }

  /// リンク許可/拒否・裸 URL オートリンク・画像原文復元・HTML コメント除去・コード言語名無害化＆
  /// 長さ上限・隣接インラインコードの非マージ境界を守る。
  func testHarnessMarkdownEnforcesSecurityLinksImagesCommentsAndCodeFenceLimits() throws {
    try assertLinkFilteringAutolinksAndImageFallback()
    assertHTMLCommentsStrippedAndCodeFenceSanitized()
    try assertAdjacentInlineCodeDoesNotMerge()
  }

  /// タスクリスト内の脚注定義を保護し、深い引用・リスト入れ子でクラッシュせず実ツリー深さを有界化する。
  func testHarnessMarkdownPreservesFootnotesInsideTaskListAndCapsNestingDepth() {
    let taskFootnotes = """
      - [ ] [^1]: 未完了 [x] タスク内注釈
      - [x] [^2]: 完了タスク内注釈
      - [X] [^3]: 大文字完了タスク内注釈
      """
    let taskBlocks = HarnessMarkdown.blocks(taskFootnotes)
    XCTAssertEqual(
      collectParagraphTexts(in: taskBlocks),
      [
        "[^1]: 未完了 [x] タスク内注釈",
        "[^2]: 完了タスク内注釈",
        "[^3]: 大文字完了タスク内注釈",
      ],
      "タスクリスト接頭辞の直後にある脚注定義が消失しない")
    if case .list(let taskFootnoteList)? = taskBlocks.first {
      XCTAssertEqual(
        taskFootnoteList.items.map(\.task), [.unchecked, .checked, .checked],
        "2 パス脚注保護と併用しても本文内 [x] で未完了タスクが完了扱いにならない")
    } else {
      XCTFail("タスクリストが生成されていない: \(taskBlocks)")
    }

    // 20,000 段の引用でもスタック溢れせず実コンテナ深さを maxDepth (8) 内に有界化する。
    let deepQuotes = String(repeating: "> ", count: 20_000) + "leaf"
    let quoteBlocks = HarnessMarkdown.blocks(deepQuotes)
    XCTAssertEqual(collectParagraphTexts(in: quoteBlocks), ["leaf"])
    XCTAssertEqual(maxContainerDepth(in: quoteBlocks), HarnessMarkdown.maxDepth)

    // 12 段ネストのリストでも実コンテナ深さを maxDepth (8) に収め、全項目テキストの順序を失わない。
    let deepLists = (0..<12).map { String(repeating: "  ", count: $0) + "- item-\($0)" }
      .joined(separator: "\n")
    let listBlocks = HarnessMarkdown.blocks(deepLists)
    XCTAssertEqual(maxContainerDepth(in: listBlocks), HarnessMarkdown.maxDepth)
    XCTAssertEqual(collectParagraphTexts(in: listBlocks), (0..<12).map { "item-\($0)" })

    // 引用 8 段直下のリストは葉リスト 1 段だけ許容し、実ツリー深さは最大 9 に収まる。
    let quotePrefix = String(repeating: "> ", count: HarnessMarkdown.maxDepth)
    let quoteThenDeepList = [
      quotePrefix + "- outer",
      quotePrefix + "  - inner",
    ].joined(separator: "\n")
    let cappedBlocks = HarnessMarkdown.blocks(quoteThenDeepList)
    XCTAssertEqual(maxContainerDepth(in: cappedBlocks), HarnessMarkdown.maxDepth + 1)
    XCTAssertEqual(collectParagraphTexts(in: cappedBlocks), ["outer", "inner"])
  }

  // MARK: - Helpers

  private func assertHeadingsAndEmptyHeadingExclusion() {
    let source = """
      # 見出し 1
      ## 見出し 2
      ### 見出し 3
      #### 見出し 4
      ##### 見出し 5
      ###### 見出し 6

      #

      ## <!-- comment only -->
      """
    let blocks = HarnessMarkdown.blocks(source)
    XCTAssertEqual(blocks.count, 6, "空見出しおよび HTML コメントのみの見出しは除外する")
    for level in 1...6 {
      XCTAssertEqual(
        blocks[level - 1],
        .heading(level: level, runs: [HarnessMarkdownInlineRun("見出し \(level)")]))
    }
  }

  private func assertTableAlignmentsAndColumnPadding() throws {
    let source = """
      | 左 | 中央 | 右 |
      | :--- | :---: | ---: |
      | **太字** | `code` | 42 |
      | 短い行 |
      """
    let blocks = HarnessMarkdown.blocks(source)
    guard case .table(let table)? = blocks.first, blocks.count == 1 else {
      return XCTFail("表ブロックが生成されていない: \(blocks)")
    }
    XCTAssertEqual(table.alignments, [.leading, .center, .trailing])
    XCTAssertEqual(table.headers.map(\.plainText), ["左", "中央", "右"])
    XCTAssertEqual(table.rows.count, 2)
    XCTAssertEqual(table.rows[0][0], [HarnessMarkdownInlineRun("太字", style: .strong)])
    XCTAssertEqual(table.rows[0][1], [HarnessMarkdownInlineRun("code", style: .code)])
    XCTAssertEqual(table.rows[0][2], [HarnessMarkdownInlineRun("42")])
    XCTAssertEqual(table.rows[1].count, 3, "不足列は最大列数へ空セルパディングされる")
    XCTAssertEqual(table.rows[1][0].plainText, "短い行")
    XCTAssertTrue(table.rows[1][1].isEmpty)
    XCTAssertTrue(table.rows[1][2].isEmpty)
  }

  private func assertListsTightLooseAndTasks() throws {
    let source = """
      3. 三番目
      4. 四番目

      - ゆるい 1

      - ゆるい 2

      * [ ] 未完了
      * [x] 完了小文字
      * [X] 完了大文字
        - 入れ子項目
      """
    let blocks = HarnessMarkdown.blocks(source)
    guard blocks.count == 3 else {
      return XCTFail("リスト 3 ブロックを期待したが \(blocks.count) 件: \(blocks)")
    }

    guard case .list(let ordered) = blocks[0] else { return XCTFail("番号付きリストでない") }
    XCTAssertEqual(ordered.kind, .ordered(start: 3))
    XCTAssertTrue(ordered.isTight)
    XCTAssertEqual(ordered.items.map(\.plainText), ["三番目", "四番目"])

    guard case .list(let loose) = blocks[1] else { return XCTFail("ルーズリストでない") }
    XCTAssertFalse(loose.isTight)
    XCTAssertEqual(loose.kind, .bullet)

    guard case .list(let tasks) = blocks[2] else { return XCTFail("タスクリストでない") }
    XCTAssertEqual(tasks.items.map(\.task), [.unchecked, .checked, .checked])
    guard case .list(let nested)? = tasks.items[2].blocks.last else {
      return XCTFail("入れ子サブリストが保持されていない")
    }
    XCTAssertEqual(nested.items.map(\.plainText), ["入れ子項目"])
  }

  private func assertTaskListIgnoresCheckboxLiteralsInBody() throws {
    let source = """
      - [ ] 記法 `[x]` に対応する
      - [ ] buy [x] item
      - [ ] 大文字 [X] を本文に含む
      - [x] 完了済みで [ ] を含む
        - [ ] 入れ子未完了 [x] 項目

      1. [ ] 番号付き未完了 [x] 項目
      2. [X] 番号付き完了 [ ] 項目
      """
    let blocks = HarnessMarkdown.blocks(source)
    guard blocks.count == 2,
      case .list(let bullets) = blocks[0],
      case .list(let ordered) = blocks[1]
    else {
      return XCTFail("箇条書き・番号付きタスクリスト 2 ブロックを期待したが: \(blocks)")
    }
    XCTAssertEqual(
      bullets.items.map(\.task), [.unchecked, .unchecked, .unchecked, .checked],
      "本文に [x] / [X] を含んでも先頭印だけで未完了・完了を判定する")
    guard case .list(let nested)? = bullets.items[3].blocks.last else {
      return XCTFail("入れ子タスクリストが保持されていない")
    }
    XCTAssertEqual(
      nested.items.map(\.task), [.unchecked],
      "字下げされた入れ子タスクでも本文の [x] で完了扱いにならない")
    XCTAssertEqual(
      ordered.items.map(\.task), [.unchecked, .checked],
      "番号付きタスクリストでも本文の [x] / [ ] に引きずられない")
  }

  private func assertTableColumnAndCellBoundaries() throws {
    // 列数上限ちょうど（32 列）は表、33 列は原文を言語なしコードブロックへフォールバック。
    let atMaxCols = makeMarkdownTable(columns: HarnessMarkdown.maxTableColumns, bodyRows: 1)
    let atMaxColsBlocks = HarnessMarkdown.blocks(atMaxCols)
    guard case .table(let wideTable)? = atMaxColsBlocks.first, atMaxColsBlocks.count == 1 else {
      return XCTFail("上限ちょうどの 32 列表が構築されない: \(atMaxColsBlocks)")
    }
    XCTAssertEqual(wideTable.columnCount, HarnessMarkdown.maxTableColumns)
    XCTAssertEqual(wideTable.rows.count, 1)

    let overCols = makeMarkdownTable(columns: HarnessMarkdown.maxTableColumns + 1, bodyRows: 1)
    XCTAssertEqual(
      HarnessMarkdown.blocks(overCols),
      [.codeBlock(language: nil, code: overCols)],
      "33 列はネイティブ表にせず原文を言語なしコードブロックへ落とす")

    // 描画セル総数上限ちょうど（20 列 × 50 行 = 1,000 セル）は表、1,001 セルは言語なしコードブロック。
    let atMaxCells = makeMarkdownTable(columns: 20, bodyRows: 49)
    let atMaxCellsBlocks = HarnessMarkdown.blocks(atMaxCells)
    guard case .table(let exactCellsTable)? = atMaxCellsBlocks.first, atMaxCellsBlocks.count == 1
    else {
      return XCTFail("上限ちょうど 1,000 セルの表が構築されない: \(atMaxCellsBlocks)")
    }
    XCTAssertEqual(exactCellsTable.columnCount, 20)
    XCTAssertEqual(exactCellsTable.rows.count, 49)

    let overByOneCell = makeMarkdownTable(columns: 1, bodyRows: HarnessMarkdown.maxTableCells)
    XCTAssertEqual(
      HarnessMarkdown.blocks(overByOneCell),
      [.codeBlock(language: nil, code: overByOneCell)],
      "ヘッダー込み 1,001 セルは原文を言語なしコードブロックへ落とす")
  }

  private func assertTableOverflowRawTextInParagraphAndBlockQuoteContext() {
    // 列欠け行でもパディング後セル総数が上限を超えれば言語なしコードブロックへ落とす。
    let paddedOverflow = makeMarkdownTable(columns: 20, bodyRows: 50, shortBody: true)
    XCTAssertEqual(
      HarnessMarkdown.blocks(paddedOverflow),
      [.codeBlock(language: nil, code: paddedOverflow)],
      "列欠け行の補完後セル総数（20 × 51 = 1,020）が上限を超えたら原文コードブロックへ落とす")

    // 段落直後（空行なし）と引用内の超過表も、前段落や外側の引用接頭辞を混ぜず原文だけ復元する。
    let overCols = makeMarkdownTable(columns: HarnessMarkdown.maxTableColumns + 1, bodyRows: 1)
    let afterParagraph = "前段落\n" + overCols
    XCTAssertEqual(
      HarnessMarkdown.blocks(afterParagraph),
      [
        .paragraph(runs: [HarnessMarkdownInlineRun("前段落")]),
        .codeBlock(language: nil, code: overCols),
      ],
      "段落直後の超過表で前段落の行を二重に取り込まない")

    let quotedOverflow = overCols.split(separator: "\n").map { "> \($0)" }.joined(separator: "\n")
    XCTAssertEqual(
      HarnessMarkdown.blocks(quotedOverflow),
      [.blockQuote(blocks: [.codeBlock(language: nil, code: overCols)])],
      "引用内の超過表は外側の引用接頭辞を除いた原文コードブロックへ落とす")
  }

  private func makeMarkdownTable(columns: Int, bodyRows: Int, shortBody: Bool = false) -> String {
    let header = "| " + (1...columns).map { "h\($0)" }.joined(separator: " | ") + " |"
    let separator = "| " + Array(repeating: "---", count: columns).joined(separator: " | ") + " |"
    let rowText =
      shortBody
      ? "| x |"
      : "| " + (1...columns).map { "v\($0)" }.joined(separator: " | ") + " |"
    var lines = [header, separator]
    lines.reserveCapacity(2 + bodyRows)
    for _ in 0..<bodyRows {
      lines.append(rowText)
    }
    return lines.joined(separator: "\n")
  }

  private func assertInlineStylesLineBreaksAndThematicBreak() {
    let source = "a\r\n***~~複合~~***\r\n\r\n---\r\n\r\nb  \nc"
    let blocks = HarnessMarkdown.blocks(source)
    XCTAssertEqual(blocks.count, 3)
    guard case .paragraph(let p1) = blocks[0] else { return XCTFail("段落 1 でない") }
    XCTAssertTrue(
      p1.contains(
        HarnessMarkdownInlineRun("複合", style: [.strong, .emphasis, .strikethrough])))
    XCTAssertTrue(p1.plainText.contains("\n"), "CRLF が LF に正規化される")
    XCTAssertEqual(blocks[1], .thematicBreak)
    guard case .paragraph(let p2) = blocks[2] else { return XCTFail("段落 2 でない") }
    XCTAssertEqual(p2.plainText, "b\nc")
  }

  private func assertLinkFilteringAutolinksAndImageFallback() throws {
    let source = """
      [安全](https://example.com/ok) [メール](mailto:a@example.com) \
      [JS](javascript:alert(1)) [ファイル](file:///etc/passwd) \
      [裸入り](https://outer.example) \
      裸 https://bare.example/path と file:///etc/hosts と ![図](https://img.example/a.png "説明")
      """
    let blocks = HarnessMarkdown.blocks(source)
    guard case .paragraph(let runs)? = blocks.first else {
      return XCTFail("段落でない: \(blocks)")
    }
    let linkedTexts = runs.compactMap { run in run.link?.webURLString.map { (run.text, $0) } }
    XCTAssertEqual(
      linkedTexts.map(\.0),
      ["安全", "メール", "裸入り", "https://bare.example/path"],
      "許可スキームの明示リンクと裸 URL のみが Web リンクになり、危険スキームと画像 URL は除外される")
    XCTAssertEqual(
      linkedTexts.map(\.1),
      [
        "https://example.com/ok",
        "mailto:a@example.com",
        "https://outer.example",
        "https://bare.example/path",
      ])
    XCTAssertTrue(runs.plainText.contains("JS"))
    XCTAssertTrue(runs.plainText.contains("ファイル"))
    XCTAssertTrue(
      runs.plainText.contains("![図](https://img.example/a.png \"説明\")"),
      "画像は外部通信せず書かれた字のまま復元される")

    // 明示リンクのラベル中に裸 URL を含んでも外側のリンク先が保たれ二重オートリンク化しない。
    let nested = HarnessMarkdown.blocks("[https://inner.example](https://outer.example)")
    guard case .paragraph(let nestedRuns)? = nested.first else { return XCTFail("段落でない") }
    let outer = try XCTUnwrap(URL(string: "https://outer.example"))
    XCTAssertEqual(
      nestedRuns, [HarnessMarkdownInlineRun("https://inner.example", link: .web(outer), linkId: 0)])
  }

  private func assertHTMLCommentsStrippedAndCodeFenceSanitized() {
    let htmlSource = """
      <!-- ブロックコメント -->

      前<!-- インライン -->後

      <div>残る HTML</div>

      <!-- 未閉鎖のブロックコメント

      消える後続行
      """
    let htmlBlocks = HarnessMarkdown.blocks(htmlSource)
    XCTAssertEqual(
      htmlBlocks.map(\.plainText),
      ["前後", "<div>残る HTML</div>"],
      "コメントのみのブロックは消え、未閉鎖ブロックコメントを含むコメントが除去され、通常 HTML は平文で残る")

    let longLang = String(repeating: "a", count: 80)
    let fenceSource = """
      ```swift\u{202E}\u{0007} title=main.swift
      let x = 1

      ```

      ```\(longLang)
      body
      ```
      """
    let fenceBlocks = HarnessMarkdown.blocks(fenceSource)
    XCTAssertEqual(fenceBlocks.count, 2)
    XCTAssertEqual(
      fenceBlocks[0],
      .codeBlock(language: "swift", code: "let x = 1\n"),
      "先頭トークン抽出し制御/Bidi を除去、末尾の単一改行のみを落とす")
    guard case .codeBlock(let cappedLang, let body) = fenceBlocks[1] else {
      return XCTFail("2 番目がコードブロックでない")
    }
    XCTAssertEqual(cappedLang?.count, 64, "言語名トークンは 64 スカラで有界化する")
    XCTAssertEqual(body, "body")
    XCTAssertEqual(HarnessMarkdown.blocks("```\n```"), [.codeBlock(language: nil, code: "")])
  }

  private func assertAdjacentInlineCodeDoesNotMerge() throws {
    let blocks = HarnessMarkdown.blocks("[`a`][1][`b`][1]\n\n[1]: https://example.com")
    guard case .paragraph(let runs)? = blocks.first else {
      return XCTFail("段落でない: \(blocks)")
    }
    let codeRuns = runs.filter { $0.style.contains(.code) }
    XCTAssertEqual(
      codeRuns.map(\.text), ["a", "b"],
      "隣接するインラインコードは同一リンク下でも自動マージせずチップ境界を保持する")
    XCTAssertEqual(
      codeRuns.map { $0.link?.webURLString },
      ["https://example.com", "https://example.com"])
  }

  private func maxContainerDepth(in blocks: [HarnessMarkdownBlock]) -> Int {
    var best = 0
    for block in blocks {
      switch block {
      case .blockQuote(let inner):
        best = max(best, 1 + maxContainerDepth(in: inner))
      case .list(let list):
        let innerBest = list.items.map { maxContainerDepth(in: $0.blocks) }.max() ?? 0
        best = max(best, 1 + innerBest)
      case .heading, .paragraph, .codeBlock, .table, .thematicBreak:
        break
      }
    }
    return best
  }
}
