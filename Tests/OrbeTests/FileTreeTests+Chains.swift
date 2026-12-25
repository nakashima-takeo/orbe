import OrbeTestSupport
import XCTest

@testable import Orbe

extension FileTreeTests {
  private func chainedTree() throws -> FileTree {
    try repo.write("guide/spec/editor/shell.md", "s\n")
    try repo.write("guide/spec/editor/files.md", "f\n")
    let tree = FileTree(root: repo.root)
    tree.isLive = true
    pumpMain(until: { self.names(tree).contains("guide/spec/editor") }, "開いていないフォルダの連なりが 1 行になる")
    return tree
  }

  func testAChainRowActsAsItsDeepestFolder() throws {
    let tree = try chainedTree()
    XCTAssertEqual(names(tree), ["docs", "guide/spec/editor", "src", "a.txt"])

    tree.toggle("guide")
    XCTAssertEqual(
      names(tree), ["docs", "guide/spec/editor", "  files.md", "  shell.md", "src", "a.txt"])
    let selected = try XCTUnwrap(tree.rows.first { $0.id == tree.selectedRowID })
    XCTAssertEqual(selected.shownName, "guide/spec/editor", "選択を含む行は連なりの行")
    XCTAssertTrue(selected.isSelected)

    tree.beginNew(isDirectory: false, in: tree.selectedDirectory)
    XCTAssertEqual(tree.input?.directory, "guide/spec/editor", "挿し先はいちばん深いフォルダ")
    XCTAssertEqual(tree.rows.firstIndex(where: \.isInput), 2, "入力行は連なりの行のすぐ下")
    tree.cancelInput()

    tree.toggle("guide")
    XCTAssertEqual(names(tree), ["docs", "guide/spec/editor", "src", "a.txt"], "もう 1 回押せば畳む")
  }

  func testAChainSplitsWhenAFolderInTheMiddleGainsAnEntryAndJoinsWhenItLosesIt() throws {
    let tree = try chainedTree()

    try repo.write("guide/spec/notes.md", "n\n")
    pumpMain(
      until: { self.names(tree) == ["docs", "guide/spec", "src", "a.txt"] }, "畳んだ行も途中で分かれる")
    tree.toggle("guide")
    XCTAssertEqual(
      names(tree), ["docs", "guide/spec", "  editor", "  notes.md", "src", "a.txt"])

    try FileManager.default.removeItem(atPath: repo.root + "/guide/spec/notes.md")
    pumpMain(
      until: { self.names(tree) == ["docs", "guide/spec/editor", "src", "a.txt"] },
      "途中の子が消えればまとまり、いちばん深いフォルダは開いていないので畳んだ形")
    tree.toggle("guide")
    XCTAssertEqual(
      names(tree), ["docs", "guide/spec/editor", "  files.md", "  shell.md", "src", "a.txt"])
  }

  func testAChainIsCheckedAgainWhenTheTreeIsShownAgain() throws {
    let tree = try chainedTree()
    tree.isLive = false

    try repo.write("guide/spec/notes.md", "n\n")
    tree.isLive = true

    pumpMain(
      until: { self.names(tree) == ["docs", "guide/spec", "src", "a.txt"] }, "見え直したときに分かれる")
  }

  func testAChainInsideAnOpenedFolderIsJoinedByTheLookahead() throws {
    try repo.write("src/gen/proto/x.pb", "p\n")
    let tree = try chainedTree()

    tree.toggle("src")

    pumpMain(until: { self.names(tree).contains("  gen/proto") }, "開いたフォルダの中の連なりが 1 行になる")
  }

  func testTheLookaheadDoesNotReadInsideANestedRepository() throws {
    XCTAssertTrue(repo.git(["init", "-q", "nested"]).isSuccess)
    try repo.write("nested/inner/x.txt", "x\n")
    try repo.write("guide/spec/editor/shell.md", "s\n")
    let tree = FileTree(root: repo.root)
    tree.isLive = true

    pumpMain(until: { self.names(tree).contains("guide/spec/editor") }, "前提: 隣の連なりが 1 行になる")
    XCTAssertTrue(self.names(tree).contains("nested"), "入れ子のリポジトリは連なりにしない")
  }

  func testTheLookaheadDoesNotReadFoldersUnderARootOutsideGit() throws {
    let plain = TestScratch.caseDir.appendingPathComponent(
      "orbe-plain-\(UUID().uuidString)", isDirectory: true)
    let root = GitWorktreeRoot.normalizedPath(plain.path)
    try repo.write("outer/inner/x.txt", "x\n", in: root)
    try repo.write("y.txt", "y\n", in: root)
    let tree = FileTree(root: root)
    tree.isLive = true
    pumpMain(until: { self.names(tree) == ["outer", "y.txt"] }, "前提: 根の一覧が出る")

    XCTAssertTrue(holds(for: 1) { self.names(tree) == ["outer", "y.txt"] }, "開いていないフォルダの中を読まない")
  }
}
