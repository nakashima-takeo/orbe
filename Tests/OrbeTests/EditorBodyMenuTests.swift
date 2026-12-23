import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// Files の本文の右クリックのメニュー——押した所と選択に合う項目だけが決まった組と順で並び、選んだ項目は、押した行・語・リンクに
/// 効く。「端末に参照を入力」は、直下の端末の入力の行へ貼るだけで、実行しない。
///
/// 壊れると何が起きるか。対象と違う行の参照が、端末やクリップボードを通してエージェントに渡る。参照を入れただけで、端末の
/// 中のプログラムが動く。変更のあるファイルで「差分を開く」が出ないか、変化の無い側の空の差分が開く。
@MainActor
final class EditorBodyMenuTests: OrbeTestCase {
  @MainActor
  private struct Hosted {
    let tab: WorkspaceTab
    let document: EditorDocument
    let surface: MetalTextSurface
    var pane: EditorPaneView { tab.group.view.editor }
  }

  /// `file` を Files の本文に開く。貼れるものがあるクリップボードを、このテスト専用に持たせる。
  private func open(_ file: URL, in tab: WorkspaceTab) throws -> Hosted {
    tab.group.editor.selectScreen(.files)
    let document = try tab.group.editor.open(file, as: .pinned)
    tab.group.view.layoutSubtreeIfNeeded()
    catchUp(document)
    let surface = try engine(document)
    let board = NSPasteboard(name: .init("orbe-test-\(UUID().uuidString)"))
    board.setString("x", forType: .string)
    addTeardownBlock { board.releaseGlobally() }
    surface.placed.view.pasteboard = board
    return Hosted(tab: tab, document: document, surface: surface)
  }

  /// `root` を根にした、日本語のエディター。
  private func editor(at root: String) -> WorkspaceTab {
    let tab = WorkspaceTab.alone(cwd: root, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    hostEditor(tab, width: 900)
    tab.group.view.editor.configure(
      translucency: ChromeTranslucency(), localization: LocalizationStore(language: .ja),
      fontResolver: ChromeFontResolver(), sidebar: EditorSidebarState())
    return tab
  }

  /// `text` のファイルを、テストのフォルダを根にしたエディターで開く。
  private func host(_ text: String) throws -> Hosted {
    try open(try caseFile("a.txt", text), in: editor(at: TestScratch.caseDir.path))
  }

  /// 本文の行 `row`・桁 `column`（どちらも 0 始まり。桁が nil なら行番号の上）を右クリックして、出たメニューを返す。
  private func rightClick(
    _ hosted: Hosted, row: Int, column: CGFloat?,
    file: StaticString = #filePath, line: UInt = #line
  ) throws -> NSMenu {
    let surface = hosted.surface
    let config = surface.config
    let point = CGPoint(
      x: column.map { surface.surfaceLayout.text.minX + ($0 + 0.5) * config.cell } ?? 8,
      y: config.topInset + (CGFloat(row) + 0.5) * config.lineHeight)
    let view = surface.placed.view
    let event = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .rightMouseDown, location: view.convert(point, to: nil), modifierFlags: [],
        timestamp: 0, windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0,
        clickCount: 1, pressure: 1), file: file, line: line)
    return try XCTUnwrap(view.menu(for: event), "メニューが出る", file: file, line: line)
  }

  private func title(_ key: L10nKey) -> String { L10n.string(key, .ja) }

  /// 区切り線で分けた組ごとの項目。
  private func groups(_ menu: NSMenu) -> [[String]] {
    menu.items.split(omittingEmptySubsequences: false, whereSeparator: \.isSeparatorItem)
      .map { $0.map(\.title) }
  }

  private func disabled(_ menu: NSMenu) -> [String] {
    menu.items.filter { !$0.isSeparatorItem && !$0.isEnabled }.map(\.title)
  }

  /// 文言が `key` の項目を選ぶ。
  private func choose(
    _ key: L10nKey, in menu: NSMenu, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let index = menu.indexOfItem(withTitle: title(key))
    guard index >= 0 else { return XCTFail("項目 \(title(key)) が無い", file: file, line: line) }
    menu.performActionForItem(at: index)
  }

  private var editing: [String] { [.menuCut, .menuCopy, .menuPaste].map(title) }
  private var references: [String] {
    [.editorMenuEnterReferenceInTerminal, .editorMenuCopyPathWithLine].map(title)
  }

  // MARK: - 並ぶ項目

  /// 検索の組は、語でも 1 行以内の選択でも出る。選択が無ければカットとコピー、貼れるものが無ければペーストが無効になる。
  func testSearchItemsFollowTheWordAndTheSelection() throws {
    let hosted = try host("let value = 1\n\nlet other = 2\n")

    let word = try rightClick(hosted, row: 0, column: 5)
    XCTAssertEqual(
      groups(word),
      [
        editing, [.editorMenuFindInFile, .editorMenuSelectAllOccurrences].map(title), references,
      ], "語の上")
    XCTAssertEqual(disabled(word), [.menuCut, .menuCopy].map(title))

    hosted.surface.selectedRange = NSRange(location: 4, length: 5)
    let selection = try rightClick(hosted, row: 0, column: 5)
    XCTAssertEqual(
      groups(selection),
      [
        editing,
        [.editorMenuFindInFile, .editorMenuFindInProject, .editorMenuSelectAllOccurrences]
          .map(title),
        references,
      ], "1 行以内の選択")
    XCTAssertEqual(disabled(selection), [])

    hosted.surface.selectedRange = NSRange(location: 4, length: 14)
    XCTAssertEqual(
      groups(try rightClick(hosted, row: 0, column: 5)), [editing, references], "複数行の選択")

    hosted.surface.selectedRange = NSRange(location: 0, length: 0)
    hosted.surface.placed.view.pasteboard.clearContents()
    let blank = try rightClick(hosted, row: 1, column: 0)
    XCTAssertEqual(groups(blank), [editing, references], "語の無い所")
    XCTAssertEqual(disabled(blank), editing)
  }

  /// リンクの上では、検索の組の代わりにリンクの組が先頭に出る。行番号の上では、選ばれた行が 1 行でも検索の組は出ない。
  func testLinksAndLineNumbersReplaceTheSearchItems() throws {
    let hosted = try host("value https://a.b/c")
    XCTAssertEqual(
      groups(try rightClick(hosted, row: 0, column: 9)),
      [[.linkOpen, .linkCopy].map(title), editing, references], "リンクの上")
    let number = try rightClick(hosted, row: 0, column: nil)
    XCTAssertEqual(groups(number), [editing, references], "行番号の上")
    XCTAssertEqual(disabled(number), [], "押した行が選ばれている")
  }

  /// 直下のタブがハーネスなら、「端末に参照を入力」は出ない。
  func testTheTerminalReferenceIsNotOfferedOverAHarness() throws {
    let hosted = try host("value\n")
    hosted.pane.underlayKind = .harness
    XCTAssertEqual(
      groups(try rightClick(hosted, row: 0, column: nil)),
      [editing, [title(.editorMenuCopyPathWithLine)]])
  }

  // MARK: - 選んだ結果

  /// 参照の行は、押した行か、選択の行（選択を終える改行の次の行は入らない）。パスは根から、根の外のファイルは絶対パス。
  func testTheCopiedReferenceNamesThePressedOrSelectedLines() throws {
    let repo = try TempGitRepo()
    try repo.write("src/a b.txt", "1\n2\n3\n4\n")
    let tab = editor(at: repo.root)
    let hosted = try open(repo.url("src/a b.txt"), in: tab)
    func copied(_ hosted: Hosted, row: Int, column: CGFloat?) throws -> String? {
      try choose(
        .editorMenuCopyPathWithLine, in: try rightClick(hosted, row: row, column: column))
      return AppPasteboard.current.string(forType: .string)
    }

    XCTAssertEqual(try copied(hosted, row: 2, column: 0), "src/a b.txt:3", "押した字の行")
    hosted.surface.selectedRange = NSRange(location: 0, length: 4)
    XCTAssertEqual(try copied(hosted, row: 1, column: 0), "src/a b.txt:1-2", "選択の行")
    XCTAssertEqual(try copied(hosted, row: 3, column: nil), "src/a b.txt:4", "押した番号の行")

    let outside = try open(try caseFile("outside.txt", "1\n"), in: tab)
    XCTAssertEqual(
      try copied(outside, row: 0, column: 0), outside.document.url.path + ":1", "根の外")
  }

  /// 「リンクを開く」は、⌘クリックと同じ安全判定を通り、不可視の文字で偽装したリンクを開かない。「リンクをコピー」は、本文に
  /// 書かれた文字列をホスト名と行の指定も含めてコピーし、不可視の文字だけを見える表記にする。
  func testADisguisedLinkIsNotOpenedAndIsCopiedVisibly() throws {
    let hosted = try host("file://other/missing/a\u{200B}b#L10-L20\n")
    try choose(.linkOpen, in: try rightClick(hosted, row: 0, column: 3))
    let window = try XCTUnwrap(hosted.pane.window)
    let sheet = try XCTUnwrap(window.attachedSheet, "開かない理由を示す")
    window.endSheet(sheet, returnCode: .alertFirstButtonReturn)

    try choose(.linkCopy, in: try rightClick(hosted, row: 0, column: 3))
    XCTAssertEqual(
      AppPasteboard.current.string(forType: .string), "file://other/missing/a\\u{200B}b#L10-L20")
  }

  /// 「ファイル内を検索」は、「同じ文字列をすべて選択」と同じ語を探す。空白の無い日本語の行でも、押した語だけが検索語になる。
  func testFindInFileSearchesThePressedWord() throws {
    let hosted = try host("この関数は設定ファイルを読み込んでから、端末へ渡す。\n")
    let menu = try rightClick(hosted, row: 0, column: 16)
    try choose(.editorMenuFindInFile, in: menu)
    XCTAssertEqual(hosted.pane.search.needle, "ファイル")

    try choose(.editorMenuSelectAllOccurrences, in: menu)
    XCTAssertEqual(hosted.document.text.substring(hosted.surface.selectedRange), "ファイル")
  }

  /// 「差分を開く」は変化のあるファイルでだけ出て、作業ツリー側に変化があればその差分を、無ければステージ済みの差分を開く。
  func testOpenDiffShowsTheSideThatHoldsTheChange() throws {
    let repo = try TempGitRepo()
    try repo.write("staged.txt", "s\n")
    try repo.write("both.txt", "b\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    try repo.write("both.txt", "again\n")
    let tab = editor(at: repo.root)
    let pane = tab.group.view.editor
    pumpMain(until: { pane.tree.status != nil }, "git の状態が届く")

    let cases: [(path: String, kind: EditorDiff.Kind)] = [
      ("both.txt", .workingTree), ("staged.txt", .staged),
    ]
    for (path, kind) in cases {
      let hosted = try open(repo.url(path), in: tab)
      let menu = try rightClick(hosted, row: 0, column: nil)
      XCTAssertEqual(groups(menu), [editing, references + [title(.editorMenuOpenDiff)]], path)
      try choose(.editorMenuOpenDiff, in: menu)
      XCTAssertEqual(
        pane.diff?.id, EditorDiff.Key(root: repo.root, path: path, kind: kind), path)
      XCTAssertEqual(tab.group.editor.screen, .changes, path)
    }

    let unchanged = try open(repo.url("a.txt"), in: tab)
    XCTAssertEqual(groups(try rightClick(unchanged, row: 0, column: nil)), [editing, references])
  }

  /// 「端末に参照を入力」は、エディターを閉じて直下の端末へ焦点を移し、端末の作業フォルダからのパスを貼り付けとして入れる。
  /// 打鍵で入れると、承認を待つプログラムが参照の数字を選択肢の番号と取り違える。↵ は送らない。
  func testEnteringTheReferencePastesItIntoTheTerminalBelow() throws {
    let repo = try TempGitRepo()
    try repo.write("src/a.txt", "1\n2\n3\n4\n")
    try repo.write("docs/spec/b.txt", "b\n")
    let dump = try dump(.paste)
    let tab = dump.tab
    let terminal = try XCTUnwrap(tab.surface)
    terminal.currentPwd = repo.root + "/docs/spec"
    dump.controller.showInEditor(tab)
    dump.controller.window.contentView?.layoutSubtreeIfNeeded()
    let hosted = try open(repo.url("src/a.txt"), in: tab)

    hosted.surface.selectedRange = NSRange(location: 2, length: 4)
    try choose(
      .editorMenuEnterReferenceInTerminal, in: try rightClick(hosted, row: 1, column: 0))
    XCTAssertFalse(tab.group.view.isEditorOpen)
    XCTAssertTrue(dump.controller.window.firstResponder === terminal)
    func pasted(_ text: String) -> String { "\u{1b}[200~\(text)\u{1b}[201~" }
    let reference = pasted("../../src/a.txt:2-3 ")
    XCTAssertEqual(dump.next(bytes: reference.utf8.count), TtyDumpTab.hex(reference))

    terminal.pasteText("x")
    let marker = pasted("x")
    XCTAssertEqual(
      dump.next(bytes: marker.utf8.count), TtyDumpTab.hex(marker), "参照と目印の間に ↵ は無い")
  }
}
