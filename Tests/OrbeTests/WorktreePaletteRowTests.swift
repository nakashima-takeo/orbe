import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class WorktreePaletteRowTests: OrbeTestCase {

  private func renderedWidth<V: View>(_ view: V, width: CGFloat) -> CGFloat {
    NSHostingController(rootView: view).sizeThatFits(in: NSSize(width: width, height: 40)).width
  }

  private func remoteBranchRow() throws -> WorktreePaletteItem {
    let sections = WorktreePaletteListBuilder.build(.init(source: .designSample)).sections
    return try XCTUnwrap(
      sections.flatMap(\.items).first { $0.label == "origin/feat/session-restore" })
  }

  func testRowNeverExceedsTheAllottedWidth() throws {
    let row = WorktreePaletteRow(
      item: try remoteBranchRow(), selected: false, listFocused: true, baseName: nil,
      mainIsOnDefaultBranch: false, onTap: {}, onHoverEnter: {}, onPickBase: {})
    let allotted: CGFloat = 120

    XCTAssertLessThanOrEqual(renderedWidth(row, width: allotted), allotted)
  }

  func testTruncatingTextDrawsNothingRatherThanAFragment() {
    let slot = TruncatingSlot("feat: session restore") { Text($0) }
    let natural = renderedWidth(slot, width: 1000)
    XCTAssertGreaterThan(natural, 0)

    XCTAssertEqual(renderedWidth(slot, width: 4), 0, "「…」も付かない幅なら欠片を描かない")
    let shortened = renderedWidth(slot, width: natural / 2)
    XCTAssertGreaterThan(shortened, 0, "読める幅があれば末尾省略で出す")
    XCTAssertLessThanOrEqual(shortened, natural / 2)
    let fullText = renderedWidth(Text("feat: session restore").fixedSize(), width: 1000)
    XCTAssertEqual(natural, fullText, "入る幅なら全文のまま")

    let padded = TruncatingSlot("feat: session restore", leading: 8) { Text($0) }
    XCTAssertEqual(renderedWidth(padded, width: 1000), natural + 8, "出すときは余白を足す")
    XCTAssertEqual(renderedWidth(padded, width: 10), 0, "畳むときは余白ごと幅 0")
  }
}
