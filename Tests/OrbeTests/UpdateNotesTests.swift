import SwiftUI
import XCTest

@testable import Orbe

final class UpdateNotesTests: OrbeTestCase {

  func testParagraphIsNotAnItem() throws {
    let notes = UpdateNotes(
      markdown: """
        ### 修正
        - `①` などの記号が小さく表示される問題を修正

        ソース: https://github.com/nakashima-takeo/orbe/tree/v0.3.1
        """)

    let section = try XCTUnwrap(notes.sections.first)
    XCTAssertEqual(notes.sections.count, 1)
    XCTAssertEqual(section.title, "修正")
    XCTAssertEqual(section.blocks.count, 2)
    guard case .list(let list) = section.blocks[0] else {
      return XCTFail("先頭ブロックはリスト")
    }
    XCTAssertEqual(list.kind, .bullet)
    XCTAssertEqual(list.items.map(\.plainText), ["① などの記号が小さく表示される問題を修正"])
    guard case .paragraph(let runs) = section.blocks[1] else {
      return XCTFail("2 番目のブロックは段落")
    }
    XCTAssertEqual(
      runs.plainText, "ソース: https://github.com/nakashima-takeo/orbe/tree/v0.3.1")
    XCTAssertEqual(
      runs.compactMap(\.link),
      [try XCTUnwrap(URL(string: "https://github.com/nakashima-takeo/orbe/tree/v0.3.1"))])
  }

  func testEmptyElementsAreDropped() throws {
    let markdown = [
      "###   ",
      "",
      "### <!-- comment only -->",
      "",
      "### 修正",
      "- 直した",
      "-",
      "-   ",
      "",
      ">   ",
      "",
      "<!-- hidden -->",
      "",
      "### 改善",
      "-",
      "-   ",
    ].joined(separator: "\n")
    let notes = UpdateNotes(markdown: markdown)

    XCTAssertEqual(notes.sections.map(\.title), ["修正", "改善"])
    XCTAssertEqual(notes.sections[0].blocks.count, 1)
    guard case .list(let list) = try XCTUnwrap(notes.sections[0].blocks.first) else {
      return XCTFail("リストである必要がある")
    }
    XCTAssertEqual(list.items.map(\.plainText), ["直した"])
    XCTAssertTrue(notes.sections[1].blocks.isEmpty, "全項目が空のリストはブロックごと除外する")
  }

  func testSectionsCarryNoOrderDependentAttributes() {
    let ordered = UpdateNotes(markdown: "### 新機能\n- A\n\n### 修正\n- B")
    let reversed = UpdateNotes(markdown: "### 修正\n- B\n\n### 新機能\n- A")

    XCTAssertEqual(ordered.sections.map(\.title), ["新機能", "修正"])
    XCTAssertEqual(reversed.sections.map(\.title), ["修正", "新機能"])
    XCTAssertEqual(ordered.sections[0], reversed.sections[1])
    XCTAssertEqual(ordered.sections[1], reversed.sections[0])
  }

  func testCategoryComesFromHeadingWord() {
    let notes = UpdateNotes(markdown: "### 新機能\n- A\n\n### 改善\n- B\n\n### 修正\n- C")

    XCTAssertEqual(notes.sections.map(\.category), [.feature, .improvement, .fix])
  }

  func testUnknownAndMissingHeadingsFallBackToNeutral() {
    let notes = UpdateNotes(markdown: "前置きの段落\n\n### 既知の問題\n- まだ直っていない")

    XCTAssertEqual(notes.sections.map(\.title), [nil, "既知の問題"])
    XCTAssertEqual(notes.sections.map(\.category), [.neutral, .neutral])
    XCTAssertEqual(notes.sections[0].blocks.map(\.plainText), ["前置きの段落"])
    XCTAssertEqual(notes.sections[1].blocks.map(\.plainText), ["まだ直っていない"])
  }

  func testSoftBreakFoldsIntoOneLine() throws {
    let notes = UpdateNotes(markdown: "### 修正\n- とても長い項目がここで\n  折り返されている場合")

    guard case .list(let list) = try XCTUnwrap(notes.sections[0].blocks.first) else {
      return XCTFail("リストである必要がある")
    }
    XCTAssertEqual(list.items.map(\.plainText), ["とても長い項目がここで 折り返されている場合"])
  }

  func testNestedItemsPreserveHierarchy() throws {
    let notes = UpdateNotes(markdown: "### 修正\n- 親項目\n  - 子項目A\n  - 子項目B")

    guard case .list(let list) = try XCTUnwrap(notes.sections[0].blocks.first) else {
      return XCTFail("親リストである必要がある")
    }
    XCTAssertEqual(list.items.count, 1)
    let parent = list.items[0]
    XCTAssertEqual(parent.blocks.count, 2)
    XCTAssertEqual(parent.blocks[0].plainText, "親項目")
    guard case .list(let child) = parent.blocks[1] else {
      return XCTFail("子リストが保持される必要がある")
    }
    XCTAssertEqual(child.items.map(\.plainText), ["子項目A", "子項目B"])
  }

  func testEmptyParentPromotesNestedChildren() throws {
    let sameKind = UpdateNotes(markdown: "### 修正\n- \n  - 子A\n  - 子B\n- \n  - \n    - 孫\n- 通常")
    guard case .list(let flat) = try XCTUnwrap(sameKind.sections[0].blocks.first) else {
      return XCTFail("リストである必要がある")
    }
    XCTAssertEqual(flat.items.map(\.plainText), ["子A", "子B", "孫", "通常"])

    let orderedChild = UpdateNotes(markdown: "### 修正\n1. A\n2.\n   2. B\n3. C")
    XCTAssertEqual(orderedChild.sections[0].blocks.count, 1, "番号付き子リストは開始番号によらず単一リストへ統合する")
    guard case .list(let promotedOrdered) = try XCTUnwrap(orderedChild.sections[0].blocks.first)
    else { return XCTFail("番号付きリストである必要がある") }
    XCTAssertEqual(promotedOrdered.kind, .ordered(start: 1))
    XCTAssertEqual(promotedOrdered.items.map(\.plainText), ["A", "B", "C"])

    try assertMixedKindEmptyParentPromotion()
    try assertTaskEmptyParentPreserved()
  }

  private func assertMixedKindEmptyParentPromotion() throws {
    let bulletSplit = UpdateNotes(
      markdown: """
        ### 修正
        - 前
        -
          1. 手順A
          2. 手順B
        - 後
        """)
    let bulletBlocks = bulletSplit.sections[0].blocks
    XCTAssertEqual(bulletBlocks.count, 3, "異種の子リストは親リストを分割して同一階層の兄弟ブロックへ繰り上げる")
    guard case .list(let before) = bulletBlocks[0],
      case .list(let promoted) = bulletBlocks[1],
      case .list(let after) = bulletBlocks[2]
    else {
      return XCTFail("分割された 3 つのリストブロックである必要がある")
    }
    XCTAssertEqual(before.kind, .bullet)
    XCTAssertEqual(before.items.map(\.plainText), ["前"])
    XCTAssertEqual(promoted.kind, .ordered(start: 1))
    XCTAssertEqual(promoted.items.map(\.plainText), ["手順A", "手順B"])
    XCTAssertEqual(after.kind, .bullet)
    XCTAssertEqual(after.items.map(\.plainText), ["後"])

    let orderedSplit = UpdateNotes(
      markdown: """
        ### 修正
        5. 五番
        6.
           - 補足
        7. 後続
        """)
    let orderedBlocks = orderedSplit.sections[0].blocks
    XCTAssertEqual(orderedBlocks.count, 3, "番号付きリスト途中の異種空親も兄弟ブロックへ分割する")
    guard case .list(let head) = orderedBlocks[0],
      case .list(let mid) = orderedBlocks[1],
      case .list(let tail) = orderedBlocks[2]
    else {
      return XCTFail("分割された 3 つのリストブロックである必要がある")
    }
    XCTAssertEqual(head.kind, .ordered(start: 5))
    XCTAssertEqual(head.items.map(\.plainText), ["五番"])
    XCTAssertEqual(mid.kind, .bullet)
    XCTAssertEqual(mid.items.map(\.plainText), ["補足"])
    XCTAssertEqual(tail.kind, .ordered(start: 6), "分割後の後続番号付きリストは出力済み件数から連番を維持する")
    XCTAssertEqual(tail.items.map(\.plainText), ["後続"])
  }

  private func assertTaskEmptyParentPreserved() throws {
    let taskParent = UpdateNotes(markdown: "### 修正\n- [x] <!-- empty -->\n  - 子項目")
    guard case .list(let taskList) = try XCTUnwrap(taskParent.sections[0].blocks.first) else {
      return XCTFail("タスクリストである必要がある")
    }
    XCTAssertEqual(taskList.items.count, 1)
    XCTAssertEqual(taskList.items[0].task, .checked, "タスク付き空親はチェックボックスを失わず保持する")
    guard case .list(let taskChild) = try XCTUnwrap(taskList.items[0].blocks.first) else {
      return XCTFail("タスク配下の子リストが保持される必要がある")
    }
    XCTAssertEqual(taskChild.items.map(\.plainText), ["子項目"])
  }

  func testCommonMarkdownBlocksAndSafeLinks() throws {
    let notes = UpdateNotes(
      markdown: """
        ## 移行手順
        1. 手順 1
        2. 手順 2

        - [x] 完了
        - [ ] 未完了

        > [安全](https://example.com) と [危険](javascript:alert(1)) と `/etc/hosts`

        ---

        ```bash
        echo ok
        ```

        | 機能 | 状態 |
        | :--- | ---: |
        | 表 | 100 |
        """)

    let section = try XCTUnwrap(notes.sections.first)
    XCTAssertEqual(section.heading?.level, 2)
    XCTAssertEqual(section.blocks.count, 6)
    guard case .list(let ordered) = section.blocks[0] else {
      return XCTFail("番号付きリストが解析される必要がある")
    }
    XCTAssertEqual(ordered.kind, .ordered(start: 1))
    XCTAssertEqual(ordered.items.map(\.plainText), ["手順 1", "手順 2"])
    guard case .list(let tasks) = section.blocks[1] else {
      return XCTFail("タスクリストが解析される必要がある")
    }
    XCTAssertEqual(tasks.items.map(\.task), [.checked, .unchecked])
    XCTAssertEqual(tasks.items.map(\.plainText), ["完了", "未完了"])
    guard case .blockQuote(let quoted) = section.blocks[2],
      case .paragraph(let quoteRuns) = quoted.first
    else {
      return XCTFail("引用ブロックが解析される必要がある")
    }
    XCTAssertEqual(
      quoteRuns.compactMap(\.link), [try XCTUnwrap(URL(string: "https://example.com"))])
    XCTAssertEqual(section.blocks[3], .thematicBreak)
    guard case .codeBlock(let language, let code) = section.blocks[4] else {
      return XCTFail("コードブロックが解析される必要がある")
    }
    XCTAssertEqual(language, "bash")
    XCTAssertEqual(code, "echo ok")
    guard case .table(let table) = section.blocks[5] else {
      return XCTFail("表が解析される必要がある")
    }
    XCTAssertEqual(table.alignments, [.leading, .trailing])
    XCTAssertEqual(table.headers.map(\.plainText), ["機能", "状態"])
    XCTAssertEqual(table.rows.map { $0.map(\.plainText) }, [["表", "100"]])
  }

  func testWebLinksAllowOnlySafeSchemesAndPropagateToAttributedString() throws {
    let markdown = """
      [HTTP](http://example.com/a) \
      [HTTPS](https://example.com/b?x=1#y) \
      [Mail](mailto:support@example.com) \
      裸 http://bare.example/1 と https://bare.example/2 \
      [JS](javascript:alert(1)) \
      [Custom](vscode://file/etc/hosts) \
      [File](file:///etc/hosts) \
      [NoHost](https:relative/path) \
      [Bidi](https://example.com/a\u{202E}b) \
      file:///etc/hosts \
      https://example.com/a\u{200B}b \
      /etc/hosts Sources/App.swift \
      `https://code.example` \
      [https://inner.example](javascript:alert(1))
      """
    let notes = UpdateNotes(markdown: markdown)
    guard case .paragraph(let runs) = try XCTUnwrap(notes.sections.first?.blocks.first) else {
      return XCTFail("段落が解析される必要がある")
    }

    let expectedURLs = try [
      "http://example.com/a",
      "https://example.com/b?x=1#y",
      "mailto:support@example.com",
      "http://bare.example/1",
      "https://bare.example/2",
    ].map { try XCTUnwrap(URL(string: $0)) }
    let linkedRuns = runs.filter { $0.link != nil }
    XCTAssertEqual(linkedRuns.compactMap(\.link), expectedURLs)
    XCTAssertEqual(
      linkedRuns.map(\.text),
      ["HTTP", "HTTPS", "Mail", "http://bare.example/1", "https://bare.example/2"])

    let attributed = UpdateNotes.attributed(of: runs)
    let attributedLinks = attributed.runs.compactMap { run -> (String, URL)? in
      guard let url = run.link else { return nil }
      return (String(attributed[run.range].characters), url)
    }
    XCTAssertEqual(attributedLinks.map(\.1), expectedURLs)
    XCTAssertEqual(
      attributedLinks.map(\.0),
      ["HTTP", "HTTPS", "Mail", "http://bare.example/1", "https://bare.example/2"])
  }
}

extension UpdateNotesTests {
  private struct ObservedCodeRun: Equatable {
    var intent: InlinePresentationIntent?
    var strikethrough: Text.LineStyle?
    var link: URL?
    var underline: Text.LineStyle?
  }

  func testBareURLsPreserveMarkdownSymbolsCoexistWithFormattingAndWorkWithFootnotes() throws {
    let markdown = """
      参照（https://example.org/path）。「https://ja.wikipedia.org/wiki/日本語」 \
      https://docs.python.org/3/library/__main__.html \
      https://example.com/a*b*c https://example.com/a~b~c \
      https://example.com/?a=1&copy;=2 https://example.org/entity&gt; \
      **https://example.org/bold** _https://example.org/em_ ~~https://example.org/del~~ \
      HTTPS://example.org/upper mailto:support@example.com MAILTO:a_b_c@example.com \
      support@example.com ![https://img.example/alt](https://img.example/a.png) \
      [https://docs.python.org/3/library/__main__.html](https://outer.example)[^1]

      [^1]: https://example.org/a_b_c
      """
    let blocks = try XCTUnwrap(UpdateNotes(markdown: markdown).sections.first?.blocks)
    guard blocks.count == 2,
      case .paragraph(let runs) = blocks[0],
      case .paragraph(let footnoteRuns) = blocks[1]
    else {
      return XCTFail("本文段落と脚注定義段落の 2 ブロックが解析される必要がある")
    }
    let linked = runs.filter { $0.link != nil }
    let expectedTexts = [
      "https://example.org/path", "https://ja.wikipedia.org/wiki/日本語",
      "https://docs.python.org/3/library/__main__.html", "https://example.com/a*b*c",
      "https://example.com/a~b~c", "https://example.com/?a=1&copy;=2",
      "https://example.org/entity", "https://example.org/bold", "https://example.org/em",
      "https://example.org/del", "HTTPS://example.org/upper", "mailto:support@example.com",
      "MAILTO:a_b_c@example.com", "https://docs.python.org/3/library/__main__.html",
    ]
    var expectedURLs = expectedTexts
    expectedURLs[1] = "https://ja.wikipedia.org/wiki/%E6%97%A5%E6%9C%AC%E8%AA%9E"
    expectedURLs[expectedURLs.count - 1] = "https://outer.example"
    XCTAssertEqual(linked.map(\.text), expectedTexts)
    XCTAssertEqual(linked.compactMap { $0.link?.absoluteString }, expectedURLs)
    let styled = linked.filter { !$0.style.isEmpty }
    XCTAssertEqual(
      styled.map(\.text),
      ["https://example.org/bold", "https://example.org/em", "https://example.org/del"])
    XCTAssertEqual(styled.map(\.style), [[.strong], [.emphasis], [.strikethrough]])
    XCTAssertTrue(
      runs.plainText.contains("https://example.org/entity>"),
      "末尾の HTML 実体参照は URL から外して通常テキストとして復元する")
    XCTAssertEqual(
      footnoteRuns.compactMap { $0.link?.absoluteString }, ["https://example.org/a_b_c"],
      "2 パス脚注保護と併用しても裸 URL 内の記号が分断されない")
  }

  func testInlineCodeInheritsOuterStylesInCompositeDecorations() throws {
    let markdown =
      "**`⌘E`** と *`--dry-run`* と ***`cmd`*** と ~~**`old`**~~ と "
      + "[**`link`**](https://example.com)"
    guard
      case .paragraph(let runs) = try XCTUnwrap(
        UpdateNotes(markdown: markdown).sections.first?.blocks.first)
    else { return XCTFail("段落が解析される必要がある") }
    let codeRuns = runs.filter { $0.style.contains(.code) }
    XCTAssertEqual(codeRuns.map(\.text), ["⌘E", "--dry-run", "cmd", "old", "link"])
    XCTAssertEqual(
      codeRuns.map(\.style),
      [
        [.code, .strong], [.code, .emphasis], [.code, .strong, .emphasis],
        [.code, .strong, .strikethrough], [.code, .strong],
      ])
    let linkURL = try XCTUnwrap(URL(string: "https://example.com"))
    XCTAssertEqual(codeRuns.last?.link, linkURL, "リンクと強調に包まれたインラインコードでも遷移先を保持する")

    let attributed = UpdateNotes.attributed(of: runs)
    let codeTexts = Set(["⌘E", "--dry-run", "cmd", "old", "link"])
    var observed: [String: ObservedCodeRun] = [:]
    for run in attributed.runs {
      let text = String(attributed[run.range].characters)
      guard codeTexts.contains(text) else { continue }
      XCTAssertEqual(run.font, Font.theme.code, "\(text) にはコードフォントが付く")
      observed[text] = ObservedCodeRun(
        intent: run.inlinePresentationIntent, strikethrough: run.strikethroughStyle,
        link: run.link, underline: run.underlineStyle)
    }
    XCTAssertEqual(observed["⌘E"], ObservedCodeRun(intent: .stronglyEmphasized))
    XCTAssertEqual(observed["--dry-run"], ObservedCodeRun(intent: .emphasized))
    XCTAssertEqual(observed["cmd"], ObservedCodeRun(intent: [.stronglyEmphasized, .emphasized]))
    XCTAssertEqual(
      observed["old"], ObservedCodeRun(intent: .stronglyEmphasized, strikethrough: .single))
    XCTAssertEqual(
      observed["link"],
      ObservedCodeRun(intent: .stronglyEmphasized, link: linkURL, underline: .single))
  }
}
