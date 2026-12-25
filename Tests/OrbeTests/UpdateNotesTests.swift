import XCTest

@testable import Orbe

final class UpdateNotesTests: OrbeTestCase {

  private func plain(_ element: UpdateNotes.Element) -> String { String(element.text.characters) }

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
    XCTAssertEqual(section.elements.map(\.kind), [.item, .paragraph])
    XCTAssertEqual(plain(section.elements[0]), "① などの記号が小さく表示される問題を修正")
    XCTAssertEqual(
      plain(section.elements[1]), "ソース: https://github.com/nakashima-takeo/orbe/tree/v0.3.1")
  }

  func testEmptyElementsAreDropped() {
    let notes = UpdateNotes(markdown: "### 修正\n- 直した\n-\n-   \n")

    XCTAssertEqual(notes.sections.count, 1)
    XCTAssertEqual(notes.sections[0].elements.count, 1)
    XCTAssertEqual(plain(notes.sections[0].elements[0]), "直した")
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
    XCTAssertEqual(notes.sections.map { $0.elements.map(\.kind) }, [[.paragraph], [.item]])
    XCTAssertEqual(notes.sections.map(\.category), [.neutral, .neutral])
  }

  func testSoftBreakFoldsIntoOneLine() {
    let notes = UpdateNotes(markdown: "### 修正\n- とても長い項目がここで\n  折り返されている場合")

    XCTAssertEqual(notes.sections[0].elements.count, 1)
    XCTAssertEqual(
      plain(notes.sections[0].elements[0]), "とても長い項目がここで 折り返されている場合")
  }

  func testNestedItemsAreKeptAsItems() {
    let notes = UpdateNotes(markdown: "### 修正\n- 親項目\n  - 子項目A\n  - 子項目B")

    XCTAssertEqual(notes.sections[0].elements.map(\.kind), [.item, .item, .item])
    XCTAssertEqual(notes.sections[0].elements.map(plain), ["親項目", "子項目A", "子項目B"])
  }

  func testUnsupportedBlocksAreIgnored() {
    let notes = UpdateNotes(markdown: "### 修正\n- 直した\n\n1. 一つ目\n\n```\ncode\n```")

    XCTAssertEqual(notes.sections.count, 1)
    XCTAssertEqual(notes.sections[0].elements.map(\.kind), [.item])
  }
}
