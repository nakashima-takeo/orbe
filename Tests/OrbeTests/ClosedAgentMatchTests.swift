import Foundation
import XCTest

@testable import Orbe

final class ClosedAgentMatchTests: OrbeTestCase {
  private func item(title: String?, sent: [String], folder: String? = nil) -> ClosedAgentItem {
    ClosedAgentItem(
      kind: .terminal(sessionId: "a", command: "claude"), cwd: folder ?? "/repo", title: title,
      sentMessages: SentMessages(sent.compactMap { SentMessages.Message($0, sentAt: .now) }),
      titleAtClose: nil, isInWorkspaceFolder: folder == nil, closedAt: .now)
  }

  private func message(_ query: String, in item: ClosedAgentItem) -> String?? {
    ClosedAgentRow.rows([item], matching: ClosedAgentMatch(query)).first.map(\.message)
  }

  func testRowsShowTheLastMatchingMessageOnlyWhenNoVisibleFieldMatches() {
    let item = item(title: "会話名", sent: ["最初の文", "色は Blue", "色は blue で", "最後"], folder: "/x/docs")

    for query in ["  ", "CLAUDE", "会話", "docs", "最初"] {
      XCTAssertEqual(message(query, in: item), "最初の文", query)
    }
    XCTAssertEqual(message(" BLUE ", in: item), "色は blue で")
    XCTAssertTrue(
      ClosedAgentRow.rows([item], matching: ClosedAgentMatch("無い語")).isEmpty)
    XCTAssertTrue(
      ClosedAgentRow.rows([item], matching: ClosedAgentMatch("/x/")).isEmpty, "探すのはフォルダー名だけ")
  }

  func testFirstMessageBecomesTheHeadingWithoutRepeatingItself() {
    let row = ClosedAgentRow.rows([item(title: nil, sent: ["最初", "次"])], matching: nil).first
    XCTAssertEqual(row?.item.heading, "最初")
    XCTAssertEqual(row?.message, .some(nil))
  }

  func testExcerptKeepsTheMatchAndDropsWhatPrecedesIt() throws {
    let match = try XCTUnwrap(ClosedAgentMatch("目印"))
    XCTAssertEqual(match.excerpt(of: "目印から始まる"), "目印から始まる")
    let text = String(repeating: "前", count: 30) + "目印と続き"
    XCTAssertEqual(match.excerpt(of: text), "…" + String(repeating: "前", count: 10) + "目印と続き")
    XCTAssertEqual(match.ranges(in: "目印と目印").count, 2)
  }

  func testBubbleShowsTheMatchOnlyOnLinesBeforeTheTruncatedOne() throws {
    let text = String(repeating: "あ", count: 40) + "目印" + String(repeating: "い", count: 40)
    let hit = try XCTUnwrap(text.range(of: "目印"))
    let font = Theme.Typography.body
    let width = ("あ" as NSString).size(withAttributes: [.font: font]).width * 20.5
    func shows(_ lines: Int) -> Bool {
      ClosedAgentBubbleFit.shows(hit, of: text, lineLimit: lines, width: width, font: font)
    }
    XCTAssertFalse(shows(2))
    XCTAssertFalse(shows(3), "3 行目の終わりは省略で隠れうる")
    XCTAssertTrue(shows(4))
  }
}
