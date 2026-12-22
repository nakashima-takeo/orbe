import AppKit
import OrbeEditorCore
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 整形表示とエディター面の結び付き——行を指す入口とコード表示、キーと焦点、描画の子プロセスの終了。
///
/// 壊れると何が起きるか。検索結果やエラーの行番号を押しても、指した行が見えない。Markdown を読んでいる間だけ ⌘F・⌘S・Esc が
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
    pumpMain(until: { pane.tree.newEntry == nil }, "Enter で入力が終わる")
    let document = try XCTUnwrap(pane.document)
    XCTAssertEqual(document.url.lastPathComponent, "new.md")
    XCTAssertTrue(window.firstResponder === document.surface.placeView, "すぐに書ける")
  }

  // MARK: - キーと焦点

  func testFindOpensByKeyAndEscapeReturnsTheFocusToTheRenderedBody() throws {
    let hosted = try hostRendered()
    let (pane, view, window) = (hosted.pane, hosted.view, hosted.window)
    try hosted.show(try caseFile("a.md", Self.numbered(20)))
    XCTAssertTrue(window.makeFirstResponder(view.responder))
    func openFind() {
      XCTAssertTrue(window.performKeyEquivalent(with: .key("f")), "⌘F は Orbe に届く")
      pumpMain(
        until: { (window.firstResponder as? NSView)?.isDescendant(of: pane.barHost) == true },
        "欄に焦点")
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
