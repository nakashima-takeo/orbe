import AppKit
import OrbeEditorCore
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 整形表示とエディター面の結び付き——行を指す入口とコード表示、文書の種類と右端のボタン、開いている間の変更、キーと焦点、描画の
/// 子プロセスの終了。
///
/// 壊れると何が起きるか。検索結果やエラーの行番号を押しても、指した行が見えない。右端のボタンが、今の文書に合わない操作になる。
/// SVG を見た後の Markdown の配置が崩れる。新しい文章に古い図が付いたまま残る。Markdown や SVG を見ている間だけ ⌘F・⌘S・⌘Q・Esc が
/// 効かない。描画の子プロセスが落ちると、読んでいた文書が白いまま戻らない。
@MainActor
final class RenderedPaneTests: OrbeTestCase {
  private static func numbered(_ count: Int) -> String {
    (1...count).map { String(format: "語%04d\n", $0) }.joined(separator: "\n")
  }

  // MARK: - 行を指す入口

  func testLineLinksAndSearchResultsShowTheLineAsCode() throws {
    let repo = try TempGitRepo(name: "rendered-pane")
    try repo.write("a.md", Self.numbered(200))
    let hosted = try hostRendered(root: repo.root)
    let (pane, session) = (hosted.pane, hosted.session)
    let document = try hosted.show(repo.url("a.md"))
    func assertShows(_ word: String, file: StaticString = #filePath, line: UInt = #line) throws {
      XCTAssertEqual(session.form(of: document.url), .code, file: file, line: line)
      XCTAssertTrue(pane.document === document, "本体はコード表示", file: file, line: line)
      let surface = try engine(document)
      let rows = try XCTUnwrap(surface.rowsBelowTop(of: word, in: document.text))
      let half = Double(surface.viewport.visibleLines) / 2
      XCTAssertEqual(rows, half, accuracy: 3, "\(word) が中央", file: file, line: line)
    }

    try hosted.scroll(to: "語0150")
    pane.openLink("\(repo.url("a.md").absoluteString)#L101")
    try assertShows("語0051")
    XCTAssertEqual(
      document.surface.selectedRange, NSRange(location: document.text.lineStart(100), length: 0))

    hosted.setForm(.rendered)
    try hosted.scroll(to: "語0010")
    pane.showProjectSearch(seed: nil)
    pane.projectSearch.setPattern("語0120")
    pane.projectSearch.search()
    pumpMain(until: { pane.projectSearch.phase == .done }, "検索が終わる")
    pane.projectSearch.click(ProjectSearch.RowID(path: "a.md", match: 0))
    try assertShows("語0120")
    XCTAssertEqual(document.text.substring(document.surface.selectedRange), "語0120")
  }

  func testANewMarkdownFileOpensAsCode() throws {
    let hosted = try hostRendered()
    let (pane, window) = (hosted.pane, hosted.window)
    pane.shell.createFile()
    let field = try inputField(pane, in: window)
    field.insertText("new.md", replacementRange: NSRange(location: 0, length: 0))
    field.keyDown(with: .key("\r", []))
    pumpMain(until: { pane.tree.input == nil }, "Enter で入力が終わる")
    let document = try XCTUnwrap(pane.document)
    XCTAssertEqual(document.url.lastPathComponent, "new.md")
    XCTAssertTrue(window.firstResponder === document.surface.placeView, "すぐに書ける")
  }

  // MARK: - 文書の種類

  /// 右端のボタンの働きは、今の文書の種類に合う。ほかの種類を見て戻った Markdown は、前と同じ見た目で出る。
  func testOpeningDifferentKindsInTurnLeavesNothingOfThePreviousDocument() throws {
    let hosted = try hostRendered()
    let (pane, session) = (hosted.pane, hosted.session)
    func assertTheButtonSwitchesTheForm(_ document: EditorDocument) throws {
      for form in [DocumentForm.code, .rendered] {
        try pane.pressFileAction()
        XCTAssertEqual(session.form(of: document.url), form, document.url.lastPathComponent)
      }
      hosted.waitShown()
    }
    func look() throws -> String {
      let look = try hosted.view.run(
        """
        const box = document.querySelector("p").getBoundingClientRect();
        return [document.body.innerText, box.left, box.top, box.width].join();
        """)
      return try XCTUnwrap(look as? String)
    }

    let markdown = try hosted.show(try caseFile("a.md", "# 見出し\n\n段落\n"))
    let before = try look()
    let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20"/>"#
    try assertTheButtonSwitchesTheForm(try hosted.show(try caseFile("b.svg", svg)))

    let page = try session.open(try caseFile("c.HTM", "<p>段落</p>\n"), as: .pinned)
    pane.layoutSubtreeIfNeeded()
    XCTAssertEqual(TestIsolation.openedInBrowser, [], "押すまで開かない")
    try pane.pressFileAction()
    XCTAssertEqual(TestIsolation.openedInBrowser, [page.url])
    try session.open(try caseFile("d.swift", "let a = 1\n"), as: .pinned)
    XCTAssertNil(pane.fileAction, "操作の無い種類では、ボタンが出ない")

    session.activate(markdown)
    hosted.waitShown()
    XCTAssertEqual(try look(), before)
    try assertTheButtonSwitchesTheForm(markdown)
  }

  // MARK: - 開いている間の変更

  /// 同じ見た目の Markdown と HTML を入れ替えても、整形表示のまま新しい本文が出る。
  func testReplacingMarkdownWithTheSameLookingHTMLKeepsTheRenderedForm() throws {
    let hosted = try hostRendered()
    let document = try hosted.show(try caseFile("a.md", "## 背景\n\n後ろの段落\n"))
    document.surface.selectedRange = NSRange(location: 0, length: 5)
    document.surface.placeView.perform(
      #selector(NSResponder.insertText(_:)), with: "<h2>背景</h2>\n\n足した段落")
    try hosted.view.waitVisible("足した段落")
    XCTAssertEqual(hosted.session.form(of: document.url), .rendered)
  }

  /// 読み直すのは、ファイルが変わった画像と、無かったファイルができた画像だけ。symlink のフォルダの下にできた画像も出る。
  func testOnlyTheImagesWhoseFilesChangedOrAppearedAreReloaded() throws {
    let repo = try TempGitRepo(name: "rendered-pane")
    for name in ["changed.png", "kept.png"] {
      try pngImage(side: 2).write(to: repo.url(name))
    }
    try FileManager.default.createDirectory(
      at: repo.url("shared"), withIntermediateDirectories: false)
    try FileManager.default.createSymbolicLink(
      at: repo.url("linked"), withDestinationURL: repo.url("shared"))
    try repo.write(
      "a.md", "![変わる図](changed.png)\n\n![変わらない図](kept.png)\n\n![後からできる図](linked/later.png)\n")
    let hosted = try hostRendered(root: repo.root)
    let view = hosted.view
    try hosted.show(repo.url("a.md"))
    func waitWidths(_ widths: String, _ message: String) throws {
      try view.wait(
        until:
          "return [...document.images].map((image) => image.naturalWidth).join() === '\(widths)'",
        message)
    }
    try waitWidths("2,2", "前提: ファイルの在る図だけが出る")

    try pngImage(side: 3).write(to: repo.url("shared/later.png"))
    try waitWidths("2,2,3", "後からできた図が出る")
    // 通知は書いた順に届くので、開く前の書き込みの通知による読み直しは、ここまでに済んでいる。
    let kept = try XCTUnwrap(try view.run("return document.images[1].src") as? String)
    try pngImage(side: 4).write(to: repo.url("changed.png"))
    try waitWidths("4,2,3", "変わった図が新しくなる")
    XCTAssertEqual(try view.run("return document.images[1].src") as? String, kept, "ほかの図は読み直さない")
  }

  /// git の管理外のフォルダの名前を変えて文書の属する根が替わった後も、図のファイルが変わるたびに新しい図が出る。
  func testAnImageIsReloadedAfterTheRootOfItsDocumentIsRenamed() throws {
    let former = TestScratch.caseDir.appendingPathComponent("former", isDirectory: true)
    try FileManager.default.createDirectory(at: former, withIntermediateDirectories: false)
    try pngImage(side: 2).write(to: former.appendingPathComponent("figure.png"))
    let hosted = try hostRendered()
    let document = try hosted.show(try caseFile("former/a.md", "![図](figure.png)\n"))
    func waitWidth(_ width: Int, _ message: String) throws {
      try hosted.view.wait(until: "return document.images[0]?.naturalWidth === \(width)", message)
    }
    try waitWidth(2, "前提: 図が出る")

    let root = RenderedReference.root(of: document.url)
    let (group, move) = (hosted.tab.group, PathMove(renaming: former.path, to: "renamed"))
    let plan = try XCTUnwrap(group.plan(move))
    try RootFiles.move(move)
    group.apply(plan, of: move)
    XCTAssertNotEqual(RenderedReference.root(of: document.url), root, "前提: 根が替わる")
    // 前の根の監視も改名を 1 回だけ知らせ、図を読み直させる。その後の変化が届くことを見るため、2 回変える。
    let figure = document.url.deletingLastPathComponent().appendingPathComponent("figure.png")
    for side in [3, 4] {
      try pngImage(side: side).write(to: figure)
      try waitWidth(side, "変わった図が新しくなる（1 辺 \(side)）")
    }
  }

  // MARK: - キーと焦点

  private func findFieldHasFocus(_ hosted: HostedRendered) -> Bool {
    (hosted.window.firstResponder as? NSView)?.isDescendant(of: hosted.pane.barHost) == true
      && hosted.pane.findField.isFocused
  }

  /// 欄に焦点を置いたまま見せ方を替えても、焦点は欄に残る。本体へ移ると、次の一致のつもりの Enter が文書に改行を入れる。
  func testChangingTheFormLeavesTheFocusInTheFindField() throws {
    let hosted = try hostRendered()
    try hosted.show(try caseFile("a.md", Self.numbered(20)))
    hosted.pane.showSearch()
    pumpMain(until: { findFieldHasFocus(hosted) }, "前提: 欄に焦点")
    for form in [DocumentForm.code, .rendered] {
      hosted.setForm(form)
      flush(hosted.window)
      XCTAssertTrue(
        findFieldHasFocus(hosted), "\(form): \(String(describing: hosted.window.firstResponder))")
    }
  }

  func testFindOpensByKeyAndEscapeReturnsTheFocusToTheRenderedBody() throws {
    let hosted = try hostRendered()
    let (pane, view, window) = (hosted.pane, hosted.view, hosted.window)
    try hosted.show(try caseFile("a.md", Self.numbered(20)))
    XCTAssertTrue(window.makeFirstResponder(view.responder))
    func openFind() {
      XCTAssertTrue(window.performKeyEquivalent(with: .key("f")), "⌘F は Orbe に届く")
      pumpMain(until: { findFieldHasFocus(hosted) }, "欄に焦点")
    }

    openFind()
    deliverKeyDown(escapeKey(in: window), to: window)
    pumpMain(until: { pane.findField.model == nil }, "欄の Esc で閉じる")
    flush(window)
    XCTAssertTrue(
      window.firstResponder === view.responder,
      "焦点は整形表示へ戻る: \(String(describing: window.firstResponder))")

    openFind()
    XCTAssertTrue(window.makeFirstResponder(view.responder))
    deliverKeyDown(escapeKey(in: window), to: window)
    pumpMain(until: { pane.findField.model == nil }, "本体の Esc でも閉じる")
    XCTAssertTrue(window.firstResponder === view.responder)
  }

  /// SVG の整形表示には探すテキストが無いので、⌘F はコード表示に替えてから欄に焦点を置く。整形表示に戻すと、探す対象の無い欄は閉じる。
  func testFindOnAnSvgSearchesItsCode() throws {
    let hosted = try hostRendered()
    let pane = hosted.pane
    let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20"><g/><g/></svg>"#
    let document = try hosted.show(try caseFile("a.svg", svg))
    XCTAssertTrue(hosted.window.makeFirstResponder(hosted.view.responder))

    XCTAssertTrue(hosted.window.performKeyEquivalent(with: .key("f")))
    XCTAssertEqual(hosted.session.form(of: document.url), .code)
    pumpMain(until: { findFieldHasFocus(hosted) }, "欄に焦点")
    let field = try XCTUnwrap(pane.findField.model)
    field.needle = "<g/>"
    field.onNeedleChange?("<g/>")
    pumpMain(until: { field.matchTotal == 2 }, "コードのテキストを探す")

    hosted.setForm(.rendered)
    XCTAssertNil(pane.findField.model)
  }

  func testSaveKeyWritesTheUnsavedTextWhileTheRenderedBodyHasFocus() throws {
    let hosted = try hostRendered()
    let url = try caseFile("a.md", "本文\n")
    let document = try hosted.show(url)
    document.surface.selectedRange = NSRange(location: 0, length: 0)
    document.surface.placeView.perform(#selector(NSResponder.insertText(_:)), with: "足した字と")
    XCTAssertTrue(hosted.window.makeFirstResponder(hosted.view.responder))

    XCTAssertTrue(hosted.window.performKeyEquivalent(with: .key("s")))
    XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "足した字と本文\n")
  }

  /// Orbe が使わない ⌘ のキーは、整形表示に焦点があってもメニューへ渡る（WebKit は、焦点を持つ間の ⌘ のキーをすべて、
  /// 処理済みとして扱う）。
  func testCommandKeysOrbeDoesNotUseAreLeftToTheMenu() throws {
    let hosted = try hostRendered()
    try hosted.show(try caseFile("a.md", "# 見出し\n"))
    XCTAssertTrue(hosted.window.makeFirstResponder(hosted.view.responder))
    XCTAssertFalse(hosted.window.performKeyEquivalent(with: .key("q")))
  }

  // MARK: - 描画の子プロセスの終了

  func testWhenTheWebProcessEndsTheDocumentStaysAsCodeAndCanBeRenderedAgain() throws {
    let hosted = try hostRendered()
    let (pane, session, view) = (hosted.pane, hosted.session, hosted.view)
    let document = try hosted.show(try caseFile("a.md", "# 見出し\n"))
    XCTAssertTrue(hosted.window.makeFirstResponder(view.responder))

    view.webViewWebContentProcessDidTerminate(try XCTUnwrap(view.responder as? WKWebView))
    XCTAssertEqual(session.form(of: document.url), .code)
    pane.layoutSubtreeIfNeeded()
    XCTAssertTrue(pane.document === document, "本体はコード表示")
    XCTAssertTrue(
      hosted.window.firstResponder === document.surface.placeView, "本体に在った焦点はコード表示へ")

    hosted.setForm(.rendered)
    XCTAssertEqual(try view.text().trimmingCharacters(in: .whitespacesAndNewlines), "見出し")
  }
}
