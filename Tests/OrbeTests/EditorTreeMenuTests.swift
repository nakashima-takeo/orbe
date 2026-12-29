import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class EditorTreeMenuTests: OrbeTestCase {
  @MainActor
  struct Hosted {
    let repo: TempGitRepo
    let tab: WorkspaceTab
    let window: NSWindow
    var pane: EditorPaneView { tab.group.view.editor }
    var tree: FileTree { pane.tree }
    var names: [String] {
      tree.rows.map { String(repeating: "  ", count: $0.depth) + $0.shownName }
    }
  }

  func host(_ files: [String], rows: [String], height: CGFloat = 400) throws -> Hosted {
    let repo = try TempGitRepo()
    for file in files { try repo.write(file, "x\n") }
    let tab = WorkspaceTab.alone(cwd: repo.root, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    tab.group.editor.selectScreen(.files)
    let window = hostEditor(tab, width: 900, height: height)
    let hosted = Hosted(repo: repo, tab: tab, window: window)
    showInJapanese(hosted.pane)
    pumpMain(until: { hosted.names == rows }, "行が揃う")
    return hosted
  }

  private func menu(_ hosted: Hosted, at point: NSPoint) -> NSMenu? {
    flush(hosted.window)
    return rightClick(hosted.pane.sideHost, at: point)
  }

  func menu(
    _ hosted: Hosted, row: Int, x: CGFloat = 80, file: StaticString = #filePath, line: UInt = #line
  ) throws -> NSMenu {
    try XCTUnwrap(
      menu(hosted, at: treeRowPoint(row, x: x)), "メニューが出る", file: file, line: line)
  }

  private func target(_ menu: NSMenu) throws -> String? {
    try choose(.editorMenuCopyRelativePath, in: menu)
    return AppPasteboard.current.string(forType: .string)
  }

  private func enter(_ name: String, _ hosted: Hosted) throws {
    let field = try inputField(hosted.pane, in: hosted.window)
    field.insertText(name, replacementRange: NSRange(location: 0, length: 0))
    field.keyDown(with: .key("\r", []))
    pumpMain(until: { hosted.tree.input == nil }, "↵ で入力が終わる")
  }

  func isFile(_ path: String, _ hosted: Hosted) -> Bool {
    FileManager.default.fileExists(atPath: hosted.repo.root + "/" + path)
  }

  private var topRow: NSPoint {
    NSPoint(x: 80, y: Theme.Layout.editorTreeTopPad + Theme.Layout.editorTreeField / 2)
  }

  func testTheItemsDependOnWhatIsPressed() throws {
    let hosted = try host(["docs/a.md", "new.txt"], rows: ["docs", "a.txt", "new.txt"])
    pumpMain(until: { hosted.tree.status?.entries["new.txt"] != nil }, "git の状態が届く")
    let copying = [.editorMenuCopyPath, .editorMenuCopyRelativePath].map(title)
    let moving = [.editorMenuRename, .editorMenuMoveToTrash].map(title)
    let folder = [
      .editorNewFile, .editorNewFolder, .editorMenuOpenInNewTab, .editorMenuRevealInFinder,
    ].map(title)
    let file = [.editorMenuEnterReferenceInTerminal, .editorMenuRevealInFinder].map(title)

    XCTAssertEqual(groups(try menu(hosted, row: 0)), [folder, copying, moving], "フォルダ")
    XCTAssertEqual(groups(try menu(hosted, row: 1)), [file, copying, moving], "変更の無いファイル")
    XCTAssertEqual(
      groups(try menu(hosted, row: 2)), [[title(.editorMenuOpenDiff)] + file, copying, moving],
      "変更のあるファイル")
    XCTAssertEqual(groups(try menu(hosted, row: 5)), [folder], "行の無い所")

    hosted.pane.underlayKind = .harness
    XCTAssertEqual(
      groups(try menu(hosted, row: 1)), [[title(.editorMenuRevealInFinder)], copying, moving],
      "直下がハーネス")
    XCTAssertNil(hosted.tree.selection, "選択は動かない")
    hosted.tree.toggle("docs")
    XCTAssertEqual(
      groups(try menu(hosted, row: 6)), [folder, [title(.editorCollapseAll)]], "開いたフォルダがある")
  }

  func testNoMenuOutsideTheRowsOfTheTree() throws {
    let hosted = try host(["docs/a.md"], rows: ["docs", "a.txt"])
    XCTAssertNil(menu(hosted, at: topRow), "絞り込みの欄の行")

    try choose(.editorNewFile, in: try menu(hosted, row: 5))
    XCTAssertEqual(hosted.names, ["", "docs", "a.txt"], "前提: 先頭が入力の行")
    XCTAssertNil(menu(hosted, at: treeRowPoint(0)), "入力の行")
    XCTAssertEqual(try target(menu(hosted, row: 1)), "docs", "入力の行の下の行")

    hosted.pane.showProjectSearch(seed: nil)
    XCTAssertNil(menu(hosted, at: treeRowPoint(1)), "検索パネル")
  }

  func testEachSegmentOfAChainIsATarget() throws {
    let hosted = try host(["guide/spec/editor/shell.md"], rows: ["guide/spec/editor", "a.txt"])
    hosted.pane.shell.open(hosted.repo.url("a.txt"), .pinned)
    let chain = ChainMetrics(["guide", "spec", "editor"])
    let left = ChainMetrics.left
    let spec = left + chain.width(0) + chain.slash
    let editor = spec + chain.width(1) + chain.slash
    let icon = left - Theme.Layout.editorFileIcon
    let blank = editor + chain.width(2) + 30
    let places: [(path: String, xs: [CGFloat])] = [
      ("guide", [left + chain.width(0) / 2]),
      ("guide/spec", [spec + chain.width(1) / 2]),
      ("guide/spec/editor", [icon, editor + chain.width(2) / 2, blank]),
    ]
    for (path, xs) in places {
      for x in xs {
        let menu = try menu(hosted, row: 0, x: x)
        XCTAssertEqual(try target(menu), path, "x = \(x)")
        menu.delegate?.menuWillOpen?(menu)
        XCTAssertEqual(hosted.tree.menuTarget, path, "x = \(x)")
        menu.delegate?.menuDidClose?(menu)
        XCTAssertNil(hosted.tree.menuTarget, "x = \(x)")
      }
    }
    XCTAssertEqual(hosted.tree.selected, "a.txt")
  }

  func testTheVisibleSegmentsOfAShortenedChainAreTargets() throws {
    let names = ["application", "components", "navigation", "sidebar-sections"]
    let path = names.joined(separator: "/")
    let hosted = try host([path + "/x.md"], rows: [path, "a.txt"])
    let chain = ChainMetrics(names)
    let right =
      Theme.Layout.editorSidebar - Theme.Layout.editorTreeInset - Theme.Layout.editorTreeRowTrailing
    let navigation = right - chain.width(3) - chain.slash - chain.width(2)
    XCTAssertLessThan(ChainMetrics.left, navigation - chain.slash - 20, "前提: components は見える")
    XCTAssertGreaterThan(
      ChainMetrics.left, navigation - chain.slash - chain.width(1), "前提: application は隠れる")

    let ellipsis = ChainMetrics.left + 3
    let places: [(path: String, xs: [CGFloat])] = [
      (path, [right - chain.width(3) / 2]),
      ("application/components/navigation", [navigation + chain.width(2) / 2]),
      ("application/components", [navigation - chain.slash - 12, ellipsis]),
    ]
    for (path, xs) in places {
      for x in xs {
        XCTAssertEqual(try target(menu(hosted, row: 0, x: x)), path, "x = \(x)")
      }
    }
  }

  func testTheTargetFollowsTheScrolledRows() throws {
    let files = (0..<30).map { String(format: "f%02d.txt", $0) }
    let hosted = try host(files, rows: ["a.txt"] + files, height: 240)
    let scroll = try XCTUnwrap(scrollView(in: hosted.pane.sideHost))
    let offset = 7.25 * Theme.Layout.editorRow
    scroll.contentView.scroll(to: NSPoint(x: 0, y: offset))
    scroll.reflectScrolledClipView(scroll.contentView)
    flush(hosted.window)
    XCTAssertEqual(scroll.documentVisibleRect.minY, offset, "前提: スクロールできた")

    XCTAssertEqual(try target(menu(hosted, row: 1)), "f07.txt")
    XCTAssertNil(menu(hosted, at: topRow))
  }

  func testNewEntriesAreCreatedDirectlyInThePressedFolder() throws {
    let hosted = try host(["guide/spec/editor/shell.md"], rows: ["guide/spec/editor", "a.txt"])
    let chain = ChainMetrics(["guide", "spec", "editor"])
    let spec = ChainMetrics.left + chain.width(0) + chain.slash + chain.width(1) / 2
    try choose(.editorNewFile, in: try menu(hosted, row: 0, x: spec))
    XCTAssertEqual(hosted.names, ["guide/spec", "  ", "  editor", "a.txt"], "途中の段の中の先頭")
    try enter("notes.md", hosted)
    XCTAssertTrue(isFile("guide/spec/notes.md", hosted))
    XCTAssertEqual(hosted.tree.selected, "guide/spec/notes.md")

    try choose(.editorNewFolder, in: try menu(hosted, row: 6))
    try enter("top", hosted)
    XCTAssertTrue(isFile("top", hosted))
  }

  func testTheInputRowIsShownWhenTheNewEntryClearsTheFilter() throws {
    let folders = (0..<20).map { String(format: "d%02d", $0) }
    let hosted = try host(
      folders.map { $0 + "/x.txt" } + ["d00/target.md"], rows: folders + ["a.txt"], height: 240)
    let scroll = try XCTUnwrap(scrollView(in: hosted.pane.sideHost))
    hosted.pane.shell.open(hosted.repo.url("d19/x.txt"), .pinned)
    pumpMain(until: { scroll.documentVisibleRect.minY > 0 }, "前提: 選択の行へスクロールする")
    hosted.tree.setFilterText("target")
    pumpMain(until: { hosted.names == ["d00", "  target.md"] }, "前提: 絞り込んでいる")

    try choose(.editorNewFile, in: try menu(hosted, row: 0))
    XCTAssertEqual(hosted.tree.input?.directory, "d00")
    _ = try inputField(hosted.pane, in: hosted.window)
    flush(hosted.window)
    XCTAssertLessThanOrEqual(
      scroll.documentVisibleRect.minY, Theme.Layout.editorRow, "2 行目の入力の行が見えている")
    try enter("new.txt", hosted)
    XCTAssertTrue(isFile("d00/new.txt", hosted))
  }

  func testItemsDoNothingOnceTheirFolderIsGone() throws {
    let hosted = try host(["docs/a.md"], rows: ["docs", "a.txt"])
    let docs = hosted.repo.root + "/docs"
    var opened: [String] = []
    var trashed: [String] = []
    hosted.tab.group.onOpenTab = { opened.append($0.path) }
    hosted.tab.group.onMoveToTrash = { trashed.append($0.path) }
    let menu = try menu(hosted, row: 0)
    try choose(.editorMenuOpenInNewTab, in: menu)
    try choose(.editorMenuRevealInFinder, in: menu)
    try choose(.editorMenuMoveToTrash, in: menu)
    XCTAssertEqual(opened, [docs])
    XCTAssertEqual(trashed, [docs])
    XCTAssertEqual(TestIsolation.revealedInFinder.map(\.path), [docs])

    try FileManager.default.removeItem(atPath: docs)
    for key in [
      L10nKey.editorNewFile, .editorMenuOpenInNewTab, .editorMenuRevealInFinder, .editorMenuRename,
      .editorMenuMoveToTrash,
    ] {
      try choose(key, in: menu)
    }
    XCTAssertNil(hosted.tree.input)
    XCTAssertEqual(opened, [docs])
    XCTAssertEqual(trashed, [docs])
    XCTAssertEqual(TestIsolation.revealedInFinder.count, 1)
  }

  func testItemsDoNothingOnceTheRootHasChanged() throws {
    let hosted = try host(["docs/a.md", "new.txt"], rows: ["docs", "a.txt", "new.txt"])
    pumpMain(until: { hosted.tree.status?.entries["new.txt"] != nil }, "git の状態が届く")
    let folder = try menu(hosted, row: 0)
    let changed = try menu(hosted, row: 2)
    try choose(.editorNewFile, in: folder)
    XCTAssertEqual(hosted.tree.input?.directory, "docs")
    let blank = try menu(hosted, row: 6)

    let other = try TempGitRepo()
    try other.write("docs/b.md", "b\n")
    hosted.tab.group.rekey(other.root)
    pumpMain(until: { hosted.names == ["docs", "a.txt"] }, "新しい根の行が揃う")
    hosted.tab.group.onMoveToTrash = { XCTFail("\($0.path) をゴミ箱に入れる") }
    for key in [L10nKey.editorNewFile, .editorMenuRename, .editorMenuMoveToTrash] {
      try choose(key, in: folder)
    }
    try choose(.editorMenuOpenDiff, in: changed)
    XCTAssertNil(hosted.tree.input)
    XCTAssertNil(hosted.pane.diff)

    hosted.tree.toggle("docs")
    try choose(.editorCollapseAll, in: blank)
    XCTAssertEqual(hosted.tree.expanded, ["docs"])
    try choose(.editorCollapseAll, in: menu(hosted, row: 6))
    XCTAssertEqual(hosted.tree.expanded, [], "今の根のメニュー")
  }
}

struct ChainMetrics {
  let names: [String]

  init(_ names: [String]) { self.names = names }

  static let left =
    Theme.Layout.editorTreeInset + Theme.Layout.editorTreeRowLeading
    + Theme.Layout.editorTreeTwistie + Theme.Layout.editorTreeTwistieGap
    + Theme.Layout.editorFileIcon + Theme.Layout.editorTreeIconGap

  var slash: CGFloat { Self.width("/", Theme.Typography.editorTreeRow) }

  func width(_ index: Int) -> CGFloat {
    Self.width(
      names[index],
      index == names.count - 1
        ? Theme.Typography.editorTreeFolder : Theme.Typography.editorTreeRow)
  }

  private static func width(_ text: String, _ font: NSFont) -> CGFloat {
    (text as NSString).size(withAttributes: [.font: font]).width
  }
}
