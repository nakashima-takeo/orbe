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
    let notes = UpdateNotes(markdown: "### 修正\n- 直した\n-\n-   \n")

    XCTAssertEqual(notes.sections.count, 1)
    guard case .list(let list) = try XCTUnwrap(notes.sections[0].blocks.first) else {
      return XCTFail("リストである必要がある")
    }
    XCTAssertEqual(list.items.map(\.plainText), ["直した"])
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
    let notes = UpdateNotes(markdown: "### 修正\n- \n  - 子A\n  - 子B\n- 通常")

    guard case .list(let list) = try XCTUnwrap(notes.sections[0].blocks.first) else {
      return XCTFail("リストである必要がある")
    }
    XCTAssertEqual(list.items.map(\.plainText), ["子A", "子B", "通常"])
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
    guard case .blockQuote(let quoted) = section.blocks[2],
      case .paragraph(let quoteRuns) = quoted.first
    else {
      return XCTFail("引用ブロックが解析される必要がある")
    }
    XCTAssertEqual(
      quoteRuns.compactMap(\.link), [try XCTUnwrap(URL(string: "https://example.com"))])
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
  }
}
