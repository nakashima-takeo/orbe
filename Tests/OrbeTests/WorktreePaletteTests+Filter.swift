import XCTest

@testable import Orbe

@MainActor
extension WorktreePaletteTests {

  func testFilterNarrowsAcrossTiersAndDropsTheQuickCreateRow() {
    let p = makeModel()
    p.query = "feat"
    p.onQueryChanged()
    XCTAssertEqual(p.visibleSections.map(\.title), [.branches(repository: "orbe")])
    XCTAssertEqual(
      p.labels,
      [
        "feat/dispatch-delete", "feat/mcp-automation", "origin/feat/session-restore",
        "feat/issue-212",
      ])
    XCTAssertEqual(p.selected, 0, "選択は一致した先頭の行")
    XCTAssertEqual(p.branchCount, 4, "左レールの件数は絞り込みで残った数")
  }

  func testFilterMatchesWorktreeByItsPath() {
    let p = makeModel()
    p.query = "pr-214"
    p.onQueryChanged()
    XCTAssertEqual(p.labels, ["fix/tab-plus"])
  }

  func testFilterMatchesTheMainRowByTheRootWord() {
    let p = makeModel()
    for query in ["本体", "root", "src/orbe"] {
      p.query = query
      p.onQueryChanged()
      XCTAssertEqual(p.labels, ["main"], query)
    }
  }

  func testFilterStaysAppliedWhenTheSourceIsReplaced() {
    let p = makeModel()
    p.query = "feat"
    p.onQueryChanged()

    p.setSource(
      .repository(
        .designSample { input in
          input.localBranches.append(
            GitBranch(name: "feat/arrived-later", relativeDate: "now", upstream: nil))
          input.localBranches.append(
            GitBranch(name: "unrelated", relativeDate: "now", upstream: nil))
        }))

    XCTAssertEqual(
      p.labels,
      [
        "feat/dispatch-delete", "feat/mcp-automation", "feat/arrived-later",
        "origin/feat/session-restore", "feat/issue-212",
      ],
      "新しく着いた行にもフィルタが効く")
  }

  func testFilterMatchesDetail() {
    let p = makeModel()
    p.query = "taro"
    p.onQueryChanged()
    XCTAssertEqual(p.labels, ["origin/feat/session-restore"], "補足（作者・相対日時）にもマッチ")
  }

  func testNoMatchLeavesTheListEmpty() {
    let p = makeModel()
    p.query = "zzz"
    p.onQueryChanged()
    XCTAssertTrue(p.items.isEmpty)
    XCTAssertTrue(p.visibleSections.isEmpty)
    XCTAssertNil(p.selectedItem)
    XCTAssertEqual(p.branchCount, 0)
  }
}
