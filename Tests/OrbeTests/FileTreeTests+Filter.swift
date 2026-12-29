import OrbeTestSupport
import XCTest

@testable import Orbe

extension FileTreeTests {
  private func shownTree() -> FileTree {
    let tree = FileTree(root: repo.root)
    tree.isLive = true
    tree.isExplorerShown = true
    return tree
  }

  private func filter(_ tree: FileTree, _ text: String) {
    tree.setFilterText(text)
    pumpMain(until: { tree.filter.shown?.text == text }, "「\(text)」の結果が届く")
  }

  func testFilteringKeepsFilesWhoseNameContainsTheTextAndTheirFoldersOpen() throws {
    try repo.write("src/sub/README.txt", "r\n")
    try repo.write("readers/x.txt", "x\n")
    let tree = shownTree()

    filter(tree, "rEAd")
    XCTAssertEqual(names(tree), ["docs", "  readme.md", "src/sub", "  README.txt"])

    filter(tree, "zzz")
    XCTAssertEqual(tree.rows, [], "合うファイルが無ければ行は無い（絞り込まないツリーに戻らない）")
    XCTAssertEqual(tree.filter.shown?.matchCount, 0)
  }

  func testFilteredRowsHaveTheSpellingOnDisk() throws {
    try requireCaseInsensitiveVolume()
    try FileManager.default.moveItem(atPath: repo.root + "/src", toPath: repo.root + "/SRC")
    let tree = shownTree()

    filter(tree, "deep")
    XCTAssertEqual(names(tree), ["SRC/sub", "  deep.md"])
    XCTAssertEqual(tree.rows.last?.id, "SRC/sub/deep.md")
  }

  func testFolderTogglesWhileFilteringStayInsideTheFilter() throws {
    let tree = shownTree()
    tree.toggle("docs")
    tree.reveal(repo.url("a.txt"))
    XCTAssertEqual(names(tree), ["docs", "  readme.md", "src", "a.txt"], "前提: docs だけ開いている")

    filter(tree, "md")
    XCTAssertEqual(names(tree), ["docs", "  readme.md", "src/sub", "  deep.md"])
    tree.toggle("docs")
    XCTAssertEqual(names(tree), ["docs", "src/sub", "  deep.md"], "押すと畳む")
    XCTAssertEqual(tree.selected, "a.txt", "選択は動かない")

    tree.setFilterText("m")
    XCTAssertEqual(
      names(tree), ["docs", "  readme.md", "src/sub", "  deep.md"],
      "新しい字の結果が届くまで、前の字の結果を全部開いた形で出したまま")
    filter(tree, "m")
    XCTAssertEqual(
      names(tree), ["docs", "  readme.md", "src", "  sub", "    deep.md", "  main.swift"],
      "字を変えると全部開いた形に戻る")
    tree.reveal(repo.url("src/sub/deep.md"))
    tree.collapseAll()
    XCTAssertEqual(names(tree), ["docs", "src"], "すべて折りたたむは、結果のフォルダだけを畳む")

    tree.setFilterText("")
    XCTAssertEqual(
      names(tree), ["docs", "  readme.md", "src", "  sub", "    deep.md", "  main.swift", "a.txt"],
      "絞り込む前の開閉に、絞り込みの間に開いたファイルの祖先を開いた形")
    XCTAssertEqual(tree.rows.first(where: \.isSelected)?.id, "src/sub/deep.md")
  }

  func testAListGitFailsToGiveIsNotTakenAsEmpty() throws {
    let tree = shownTree()
    pumpMain(until: { tree.status != nil }, "前提: 管理下と判定して status を取る")
    let index = repo.root + "/.git/index"
    let intact = try Data(contentsOf: URL(fileURLWithPath: index))
    try Data("broken".utf8).write(to: URL(fileURLWithPath: index))

    tree.setFilterText("md")
    pumpMain(until: { tree.filter.listFailed }, "取れなかったと示す")
    XCTAssertNil(tree.filter.shown, "一致 0 件の結果を出さない")

    try intact.write(to: URL(fileURLWithPath: index))
    try repo.write("src/new.md", "n\n")
    pumpMain(until: { tree.filter.shown?.text == "md" }, "次の変化で取り直す")
    XCTAssertEqual(
      names(tree), ["docs", "  readme.md", "src", "  sub", "    deep.md", "  new.md"])
    XCTAssertFalse(tree.filter.listFailed)
  }

  func testAGitFailureAfterAListKeepsTheResultsOfThePreviousList() throws {
    let tree = shownTree()
    filter(tree, "md")
    let before = names(tree)
    XCTAssertEqual(before, ["docs", "  readme.md", "src/sub", "  deep.md"], "前提: 一覧を取れている")
    let index = repo.root + "/.git/index"
    let intact = try Data(contentsOf: URL(fileURLWithPath: index))
    try Data("broken".utf8).write(to: URL(fileURLWithPath: index))

    try repo.write("src/new.md", "n\n")
    pumpMain(until: { tree.filter.isStale }, "変化で取り直し、git が失敗する")
    XCTAssertEqual(names(tree), before, "前に取れた一覧での結果が残る")
    XCTAssertFalse(tree.filter.listFailed, "取れなかったとは示さない")
    filter(tree, "deep")
    XCTAssertEqual(names(tree), ["src/sub", "  deep.md"], "字を変えても前の一覧で照合する")
    XCTAssertFalse(tree.filter.listFailed)

    try intact.write(to: URL(fileURLWithPath: index))
    try repo.write("src/deeper.md", "d\n")
    pumpMain(
      until: { self.names(tree) == ["src", "  sub", "    deep.md", "  deeper.md"] },
      "git が直れば、次の変化で取り直す")
  }

  func testMatchesBeyondTheLimitAreCutAtTheLimit() {
    let root = URL(fileURLWithPath: repo.root)
    let limit = FileTreeFilter.matchLimit
    let over = FileTreeFilter.index(
      root: root, paths: (0...limit).map { "d/m\($0).txt" }, isTruncated: false)
    let exact = FileTreeFilter.index(
      root: root, paths: (1...limit).map { "d/m\($0).txt" }, isTruncated: false)

    let cut = FileTreeFilter.result(of: over, text: "m")
    let whole = FileTreeFilter.result(of: exact, text: "m")

    XCTAssertEqual(cut.matchCount, limit)
    XCTAssertEqual(cut.children["d"]?.count, limit, "行に出すのも上限まで")
    XCTAssertTrue(cut.matchesTruncated)
    XCTAssertEqual(whole.matchCount, limit)
    XCTAssertFalse(whole.matchesTruncated)
  }
}
