import Foundation
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ツリーで改名したときの検索結果。壊れると、改名した後の結果の行を押しても開けない。畳んだまとまりが開き、選んでいた行を
/// 見失う。
extension ProjectSearchTests {
  /// 根の直下の `name` を `next` に改名し、検索へ知らせる。
  private func rename(_ name: String, to next: String, in fixture: Fixture) throws {
    let move = PathMove(renaming: fixture.repo.root + "/" + name, to: next)
    try RootFiles.move(move)
    for document in fixture.session.documents {
      if let path = move.destination(of: GitWorktreeRoot.normalizedPath(document.url.path)) {
        document.move(to: URL(fileURLWithPath: path).resolvingSymlinksInPath())
      }
    }
    fixture.search.pathsDidMove(try XCTUnwrap(move.relative(to: fixture.repo.root)))
  }

  /// 結果は検索し直さずに新しいパスになり、折りたたみと選択は付いていく。
  func testRenamingAFolderMovesItsResultsWithTheirFoldingAndSelection() throws {
    let f = try fixture()
    for path in ["old/a.txt", "old/b.txt", "z.txt"] { try f.repo.write(path, "needle\n") }
    search(f.search, "needle")
    f.search.toggleCollapse("old/a.txt")
    f.search.select(match("old/b.txt", 0))

    try rename("old", to: "new", in: f)
    XCTAssertEqual(f.search.phase, .done)
    XCTAssertEqual(
      rowIDs(f.search),
      [
        header("z.txt"), match("z.txt", 0), header("new/a.txt"), header("new/b.txt"),
        match("new/b.txt", 0),
      ])
    XCTAssertEqual(f.search.selection, match("new/b.txt", 0))
  }

  /// 検索の途中の改名では、前のパスの結果が混ざらない。
  func testRenamingDuringASearchLeavesNoResultAtTheFormerPath() throws {
    let f = try fixture()
    try f.repo.write("old/a.txt", "needle\n")
    _ = try f.session.open(f.repo.url("old/a.txt"), as: .pinned)
    f.search.setPattern("needle")
    f.search.search()

    try rename("old", to: "new", in: f)
    pumpMain(until: { f.search.phase == .done }, "検索が終わる")
    XCTAssertEqual(paths(f.search), ["new/a.txt"])
  }
}
