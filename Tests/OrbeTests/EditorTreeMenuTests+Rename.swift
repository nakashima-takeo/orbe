import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ツリーの「名前を変更」——行と入れ替わった入力の行で新しい名前を打ち、↵ で改名する。
///
/// 壊れると何が起きるか。打ち始めると拡張子まで消える。改名した拍子に、開いていたフォルダが全部閉じ、見ていたファイルの選択が
/// 外れる。連なりの途中のフォルダを選んだのに、いちばん深いフォルダの名前が変わる。名前の大文字と小文字だけを変えると、git の
/// 変更の印と差分が消える。
extension EditorTreeMenuTests {
  /// 押した行（連なりなら、横の位置 `x` の段）の名前を変える入力欄。
  private func beginRename(_ hosted: Hosted, row: Int, x: CGFloat = 80) throws -> NSTextView {
    try choose(.editorMenuRename, in: try menu(hosted, row: row, x: x))
    return try inputField(hosted.pane, in: hosted.window)
  }

  /// 欄の字を `name` に打ち替えて ↵ を押す。
  private func enter(_ name: String, in field: NSTextView) {
    field.insertText(name, replacementRange: NSRange(location: 0, length: field.string.utf16.count))
    field.keyDown(with: .key("\r", []))
  }

  /// `files` を足したリポジトリを根にし、ツリーの改名を、この連だけを相手に行う面。
  private func hostRenaming(_ files: [String], rows: [String]) throws -> Hosted {
    let hosted = try host(files, rows: rows)
    hosted.tab.group.onRename = { [weak group = hosted.tab.group] move in
      group?.rename(
        URL(fileURLWithPath: move.from), to: (move.to as NSString).lastPathComponent) ?? false
    }
    return hosted
  }

  /// 入力の行は元の行と入れ替わり、元の名前が入る。初めに選ばれるのは、ファイルなら最後の拡張子を除いた部分、フォルダと、
  /// 「.」で始まり拡張子の無い名前なら全体。
  func testTheInputStartsWithTheNameSelectedWithoutItsExtension() throws {
    let rows = ["docs.v1", ".config", "a.txt", "b.tar.gz"]
    let hosted = try host(["docs.v1/a.md", ".config", "b.tar.gz"], rows: rows)
    for (row, selected) in [(0, "docs.v1"), (1, ".config"), (3, "b.tar")] {
      let field = try beginRename(hosted, row: row)
      XCTAssertEqual(hosted.names, rows)
      XCTAssertEqual(hosted.tree.rows.map(\.isInput), rows.indices.map { $0 == row })
      XCTAssertEqual(field.string, rows[row])
      XCTAssertEqual(
        (field.string as NSString).substring(with: field.selectedRange()), selected)
      hosted.tree.cancelInput()
    }
  }

  /// フォルダを改名しても、開閉はそのままで、ほかの行の選択は動かない。改名したフォルダの中を選んでいれば、選択は
  /// 新しいパスに付いていく。文書は開かない。
  func testRenamingAFolderKeepsWhatIsOpenAndSelected() throws {
    let hosted = try hostRenaming(["docs/sub/x.md", "docs/z.md"], rows: ["docs", "a.txt"])
    hosted.tree.reveal(hosted.repo.url("docs/sub/x.md"))
    hosted.tree.reveal(hosted.repo.url("a.txt"))
    XCTAssertEqual(hosted.names, ["docs", "  sub", "    x.md", "  z.md", "a.txt"], "前提")

    enter("guide", in: try beginRename(hosted, row: 0))
    XCTAssertEqual(hosted.names, ["guide", "  sub", "    x.md", "  z.md", "a.txt"])
    XCTAssertEqual(hosted.tree.selected, "a.txt")

    hosted.tree.reveal(hosted.repo.url("guide/sub/x.md"))
    enter("part", in: try beginRename(hosted, row: 1))
    XCTAssertEqual(hosted.names, ["guide", "  part", "    x.md", "  z.md", "a.txt"])
    XCTAssertEqual(hosted.tree.selected, "guide/part/x.md")
    guard case .file(let url, _, _) = hosted.tree.rows[2].kind else { return XCTFail("ファイルの行") }
    XCTAssertEqual(url.resolvingSymlinksInPath(), hosted.repo.url("guide/part/x.md"))
    XCTAssertTrue(hosted.tab.group.editor.documents.isEmpty)
  }

  /// 連なりの途中の段を押せば、その段のフォルダだけを改名する。
  func testAFolderInTheMiddleOfAChainIsRenamed() throws {
    let hosted = try hostRenaming(
      ["guide/spec/editor/shell.md"], rows: ["guide/spec/editor", "a.txt"])
    let chain = ChainMetrics(["guide", "spec", "editor"])
    let spec = ChainMetrics.left + chain.width(0) + chain.slash + chain.width(1) / 2
    let field = try beginRename(hosted, row: 0, x: spec)
    XCTAssertEqual(field.string, "spec")
    enter("rules", in: field)
    XCTAssertEqual(hosted.names, ["guide/rules/editor", "a.txt"])
    XCTAssertTrue(isFile("guide/rules/editor/shell.md", hosted))
  }

  /// 使えない名前（既にある・空・「/」入り）の ↵ では、ファイルに触れず、打った名前のまま入力に留まる。元の名前のままの ↵ では、
  /// 入力を終える。
  func testReturnStaysOnANameThatCannotBeUsed() throws {
    let hosted = try hostRenaming(["b.txt"], rows: ["a.txt", "b.txt"])
    let field = try beginRename(hosted, row: 0)
    for name in ["b.txt", " ", "x/y"] {
      enter(name, in: field)
      XCTAssertEqual(hosted.tree.input?.name, name)
    }
    enter("a.txt", in: field)
    XCTAssertNil(hosted.tree.input)
    XCTAssertEqual(hosted.names, ["a.txt", "b.txt"])
    XCTAssertEqual(try String(contentsOf: hosted.repo.url("a.txt"), encoding: .utf8), "one\n")
    XCTAssertEqual(try String(contentsOf: hosted.repo.url("b.txt"), encoding: .utf8), "x\n")
  }

  /// 入力の間に元の項目が外で消えれば、入力を終える。
  func testTheInputEndsWhenItsItemDisappears() throws {
    let hosted = try host(["b.txt"], rows: ["a.txt", "b.txt"])
    _ = try beginRename(hosted, row: 1)
    try FileManager.default.removeItem(at: hosted.repo.url("b.txt"))
    pumpMain(until: { hosted.tree.input == nil }, "入力が終わる")
    XCTAssertEqual(hosted.names, ["a.txt"])
  }

  /// フォルダの名前の大文字と小文字だけを変えても、中のファイル（git は前の綴りのまま覚えている）は、変更のあるファイルのまま——
  /// 状態の字が付き、「差分を開く」が index の版との差分を開き、文書の git の印も index の版と比べて出る。
  func testAFolderRenamedOnlyInCaseKeepsTheGitStateOfItsFiles() throws {
    try requireCaseInsensitiveVolume()
    let hosted = try hostRenaming(["docs/a.md"], rows: ["docs", "a.txt"])
    XCTAssertTrue(hosted.repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(hosted.repo.git(["commit", "-qm", "docs"]).isSuccess)
    try hosted.repo.write("docs/a.md", "x\nchanged\n")
    hosted.tree.toggle("docs")
    pumpMain(
      until: { hosted.tree.status?.entries["docs/a.md"]?.unstaged == .modified }, "変更が届く")

    enter("Docs", in: try beginRename(hosted, row: 0))
    XCTAssertEqual(hosted.names, ["Docs", "  a.md", "a.txt"])
    guard case .file(_, let badge, _) = hosted.tree.rows[1].kind else {
      return XCTFail("ファイルの行")
    }
    XCTAssertEqual(badge, .modified)

    let document = try hosted.tab.group.editor.open(hosted.repo.url("Docs/a.md"), as: .pinned)
    pumpMain(until: { document.baseline == "x\n" }, "index の版が届く")

    try choose(.editorMenuOpenDiff, in: try menu(hosted, row: 1))
    let diff = try XCTUnwrap(hosted.pane.diff)
    pumpMain(until: { diff.content == .ready }, "差分が届く")
    XCTAssertTrue(diff.document === document)
  }
}
