import XCTest

@testable import Orbe

/// ヘッダ ❯ の絞り込み（本体とブランチ項目を横断するローカル照合）。壊れると、打った語に合う行が出ない・合わない
/// 行が残る・左レールの件数が一覧と食い違う、のどれかになる。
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

  /// worktree の行はパスでも引ける。
  func testFilterMatchesWorktreeByItsPath() {
    let p = makeModel()
    p.query = "pr-214"
    p.onQueryChanged()
    XCTAssertEqual(p.labels, ["fix/tab-plus"])
  }

  /// 本体の行は、ブランチ名・パスのほか「本体」の語（どの言語の表記でも）で引ける。
  func testFilterMatchesTheMainRowByTheRootWord() {
    let p = makeModel()
    for query in ["本体", "root", "src/orbe"] {
      p.query = query
      p.onQueryChanged()
      XCTAssertEqual(p.labels, ["main"], query)
    }
  }

  /// 絞り込み中に裏の列挙の引き直しで行が差し替わっても、入力中のフィルタは新しい行に効いたまま。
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

  /// 既存の行が 1 つも合わず作成行も出なければ、一覧は空になる（下部プレビューが一致なしを言う）。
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
