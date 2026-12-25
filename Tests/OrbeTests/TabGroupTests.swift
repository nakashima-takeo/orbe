import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

@MainActor
final class TabGroupTests: OrbeTestCase {
  private func file(_ name: String) throws -> URL {
    let url = TestScratch.caseDir.appendingPathComponent(name)
    try Data("x".utf8).write(to: url)
    return url.resolvingSymlinksInPath()
  }

  private func group(_ state: GroupState? = nil) -> TabGroup {
    TabGroup(key: "/tmp", state: state?.editor, editorSurfaces: EditorSurfaces(queriesRoot: nil))
  }

  func testGroupStateCarriesOpenDocumentsAndTheActive() throws {
    let group = group()
    XCTAssertNil(group.groupState(), "文書も問いも無ければ書かない")
    let a = try group.editor.open(try file("a.txt"), as: .pinned)
    let b = try group.editor.open(try file("b.txt"), as: .preview)
    group.editor.activate(a)
    XCTAssertEqual(
      group.groupState(),
      GroupState(
        root: "/tmp",
        editor: EditorState(
          documents: .init(open: [a.url.path, b.url.path], active: a.url.path, preview: b.url.path))
      ))
  }

  func testOpenFileOpensAPinnedTab() throws {
    let group = group()
    try group.openFile(try file("a.txt"))
    XCTAssertNil(group.editor.preview)
    let b = try group.editor.open(try file("b.txt"), as: .preview)
    try group.openFile(b.url)
    XCTAssertNil(group.editor.preview, "仮の文書は普通に変わる")
  }

  func testRestoredStateIsKeptUntilMaterializationAndThenOpened() throws {
    let a = try file("a.txt")
    let state = GroupState(
      root: "/tmp",
      editor: EditorState(
        documents: .init(open: [a.path, "/nonexistent/z.txt"], active: a.path, preview: a.path)))
    let group = group(state)
    XCTAssertTrue(group.editor.documents.isEmpty, "復元時は開かない")
    XCTAssertEqual(group.groupState(), state, "未消費のまま同じ形で書き戻す")

    var changes = 0
    group.onEditorChange = { changes += 1 }
    group.materialize()
    XCTAssertEqual(group.editor.documents.map(\.url), [a], "読めないパスは黙って落ちる")
    XCTAssertEqual(group.editor.activeDocument?.url, a)
    XCTAssertEqual(group.editor.preview?.url, a, "仮の文書は仮のまま戻る")
    XCTAssertEqual(changes, 1)
    XCTAssertEqual(
      group.groupState()?.editor,
      EditorState(documents: .init(open: [a.path], active: a.path, preview: a.path)),
      "以後は開いている文書を書く")

    group.editor.close(try XCTUnwrap(group.editor.activeDocument))
    group.materialize()
    XCTAssertNil(group.groupState(), "全部閉じれば消費済みの状態は戻らない（2 度目の materialize も何もしない）")
  }

  func testTheSearchQueryIsRestoredWithoutSearchingAndWrittenBack() throws {
    let query = SearchQuery(pattern: "needle", wholeWord: true)
    let group = group(GroupState(root: "/tmp", editor: EditorState(search: query)))
    let search = group.view.editor.projectSearch
    XCTAssertEqual(search.query, query, "入力欄に戻る")
    XCTAssertEqual(search.phase, .idle, "復元では探さない")
    XCTAssertEqual(group.groupState()?.editor, EditorState(search: query))

    var changes = 0
    group.onEditorChange = { changes += 1 }
    search.toggle(.matchCase)
    XCTAssertEqual(changes, 1, "問いの変化は保存のきっかけ")
    XCTAssertEqual(
      group.groupState()?.editor.search,
      SearchQuery(pattern: "needle", matchCase: true, wholeWord: true))
  }

  func testARestoredGroupOpensOnTheChosenScreenOrOnTheOneItsRootDecides() throws {
    let root = GitWorktreeRoot.root(of: try TempGitRepo().root)
    let surfaces = EditorSurfaces(queriesRoot: nil)
    XCTAssertEqual(TabGroup(key: root, editorSurfaces: surfaces).editor.screen, .changes)
    XCTAssertEqual(
      TabGroup(key: TestScratch.caseDir.path, editorSurfaces: surfaces).editor.screen, .files)
    let restored = TabGroup(key: root, state: EditorState(screen: .files), editorSurfaces: surfaces)
    XCTAssertEqual(restored.editor.screen, .files)
  }

  func testAGroupWhoseChangesDiffOnlyOpenedByItselfOpensOnFilesOutsideGit() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    let repo = try TempGitRepo()
    try repo.write("a.txt", "edited\n")
    let tab = WorkspaceTab.alone(cwd: repo.root, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    hostEditor(tab, width: 900)
    let pane = tab.group.view.editor
    pumpMain(until: { pane.diffList != nil }, "前提: Changes の一覧が自動で出る")
    XCTAssertNil(tab.group.groupState(), "画面を選んでいないので、書くものが無い")

    tab.group.rekey(TestScratch.caseDir.path)
    XCTAssertEqual(tab.group.editor.screen, .files)
    tab.group.editor.selectScreen(.changes)
    XCTAssertNil(pane.diffList, "前の根の差分の表示は残らない")
  }

  func testRekeyMovesTheKeyAndTheEditorRoot() throws {
    let group = group()
    let a = try group.editor.open(try file("a.txt"), as: .pinned)
    let next = TestScratch.caseDir.path
    group.rekey(next)
    XCTAssertEqual(group.key, next)
    XCTAssertEqual(group.view.editor.tree.root, next)
    XCTAssertEqual(group.groupState()?.root, next)
    XCTAssertTrue(group.editor.activeDocument === a)
  }

  func testAbsorbAppendsDocumentsAndKeepsTheDestinationsActive() throws {
    let dest = group()
    let from = group()
    let shared = try file("shared.txt")
    let a = try dest.editor.open(try file("a.txt"), as: .pinned)
    _ = try dest.editor.open(shared, as: .pinned)
    let edited = try from.editor.open(shared, as: .pinned)
    edited.surface.placeView.perform(Selector(("insertText:")), with: "y")
    let b = try from.editor.open(try file("b.txt"), as: .pinned)
    var changes = 0
    dest.onEditorChange = { changes += 1 }

    dest.absorb(from)

    XCTAssertEqual(dest.editor.documents.map(\.url), [shared, a.url, b.url])
    XCTAssertTrue(dest.editor.documents[0] === edited, "元だけが未保存なら元の文書が入る")
    XCTAssertTrue(dest.editor.activeDocument === edited, "行き先の焦点の位置を保ち、入れ替わった文書が焦点")
    XCTAssertTrue(from.editor.documents.isEmpty)
    XCTAssertEqual(changes, 1, "変化は 1 本の通知")
    XCTAssertTrue(dest.view.editor.document === edited, "行き先の面は自分の焦点の文書を見せる")
    XCTAssertNil(from.view.editor.document, "元の面は文書を手放す")
  }

  func testAbsorbKeepsTheDestinationWhenBothAreDirty() throws {
    let dest = group()
    let from = group()
    let shared = try file("shared.txt")
    let mine = try dest.editor.open(shared, as: .pinned)
    mine.surface.placeView.perform(Selector(("insertText:")), with: "m")
    let theirs = try from.editor.open(shared, as: .pinned)
    theirs.surface.placeView.perform(Selector(("insertText:")), with: "t")

    dest.absorb(from)

    XCTAssertEqual(dest.editor.documents.count, 1)
    XCTAssertTrue(dest.editor.documents[0] === mine)
  }

  func testAbsorbIntoAnEmptyGroupTakesTheActiveAndThePreview() throws {
    let dest = group()
    let from = group()
    let a = try from.editor.open(try file("a.txt"), as: .pinned)
    let p = try from.editor.open(try file("p.txt"), as: .preview)
    from.editor.activate(a)

    dest.absorb(from)

    XCTAssertTrue(dest.editor.activeDocument === a)
    XCTAssertTrue(dest.editor.preview === p)
  }

  func testAbsorbPinsTheTemporaryTabThatTakesOverAnUnsavedDocument() throws {
    let dest = group()
    let from = group()
    let url = try file("a.txt")
    _ = try dest.editor.open(url, as: .preview)
    let edited = try from.editor.open(url, as: .pinned)
    edited.surface.placeView.perform(Selector(("insertText:")), with: "y")

    dest.absorb(from)
    _ = try dest.editor.open(try file("b.txt"), as: .preview)

    XCTAssertTrue(dest.editor.documents.contains { $0 === edited })
  }

  func testAbsorbedDocumentKeepsFollowingItsFile() throws {
    let dest = group()
    let from = group()
    let url = try file("a.txt")
    let moved = try from.editor.open(url, as: .pinned)
    moved.surface.placeView.perform(Selector(("insertText:")), with: "mine ")
    dest.absorb(from)
    var changes = 0
    dest.onEditorChange = { changes += 1 }

    try Data("theirs".utf8).write(to: url)

    pumpMain(until: { moved.isDiskChanged }, "未保存なら印が立つ")
    XCTAssertEqual(changes, 1, "印の変化は行き先の連の通知に載る")
  }

  func testAbsorbCarriesThePendingDocuments() throws {
    let a = try file("a.txt")
    let b = try file("b.txt")
    let pending = { (path: String) in
      GroupState(
        root: "/tmp", editor: EditorState(documents: .init(open: [path], active: path)))
    }
    let waiting = group(pending(a.path))
    waiting.absorb(group(pending(b.path)))
    XCTAssertEqual(
      waiting.groupState()?.editor.documents,
      .init(open: [a.path, b.path], active: a.path), "まだ載っていない行き先は復元待ちに合わせる")

    let shown = group()
    shown.materialize()
    shown.absorb(group(pending(b.path)))
    XCTAssertEqual(shown.editor.documents.map(\.url), [b], "載っている行き先はその場で開く")
  }

  func testAbsorbIntoAGroupNotYetShownKeepsItsPendingDocumentsInTheState() throws {
    let a = try file("a.txt")
    let waiting = group(
      GroupState(
        root: "/tmp", editor: EditorState(documents: .init(open: [a.path], active: a.path))))
    let from = group()
    let b = try from.editor.open(try file("b.txt"), as: .pinned)

    waiting.absorb(from)

    XCTAssertEqual(
      waiting.groupState()?.editor.documents,
      .init(open: [b.url.path, a.path], active: b.url.path))
  }
}
