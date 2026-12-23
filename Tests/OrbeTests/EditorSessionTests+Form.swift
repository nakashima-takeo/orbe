import OrbeTestSupport
import XCTest

@testable import Orbe

/// 見せ方の決まり方と寿命——整形できる文書は開けば整形表示で、選んだ見せ方は開いているファイルの一覧に在る間だけ残る。
///
/// 壊れると何が起きるか。Markdown を開くたびにボタンを押す手間が戻る。コード表示で直している最中に、ほかの文書へ移って
/// 戻ると整形表示に替わる。
extension EditorSessionTests {
  private func renderingSession() throws -> EditorSession {
    EditorSession(
      surfaces: EditorSurfaces(queriesRoot: nil, rendered: try makeRenderedView()),
      defaultScreen: .files)
  }

  func testMarkdownOpensRenderedAndOtherFilesHaveNoForm() throws {
    let session = try renderingSession()
    let markdown = try ["a.md", "b.markdown", "C.MD"].map { try caseFile($0, "# 見出し\n") }
    for url in markdown {
      let document = try session.open(url, as: .pinned)
      XCTAssertEqual(session.form(of: document.url), .rendered, url.lastPathComponent)
    }
    let text = try session.open(try caseFile("d.txt", "字\n"), as: .pinned)
    XCTAssertNil(session.form(of: text.url), "整形できない文書に見せ方は無い")

    let restored = try renderingSession()
    restored.restore(paths: [markdown[0].path], active: markdown[0].path, preview: nil)
    XCTAssertEqual(restored.form(of: try XCTUnwrap(restored.activeURL)), .rendered, "復元しても整形表示")
  }

  func testTheChosenFormLastsWhileTheDocumentStaysOpen() throws {
    let session = try renderingSession()
    let file = try caseFile("a.md", "# 見出し\n")
    let document = try session.open(file, as: .pinned)
    session.setForm(.code, of: document.url)

    try session.open(try caseFile("b.md", "b\n"), as: .pinned)
    session.activate(document)
    XCTAssertEqual(session.form(of: document.url), .code, "移って戻っても残る")
    try session.open(file, as: .pinned)
    XCTAssertEqual(session.form(of: document.url), .code, "開き直しても残る")

    session.close(document)
    let reopened = try session.open(file, as: .pinned)
    XCTAssertEqual(session.form(of: reopened.url), .rendered, "閉じて開けば整形表示")
  }

  func testAReplacedPreviewForgetsItsForm() throws {
    let session = try renderingSession()
    let file = try caseFile("a.md", "# 見出し\n")
    let preview = try session.open(file, as: .preview)
    session.setForm(.code, of: preview.url)
    try session.open(try caseFile("b.md", "b\n"), as: .preview)
    let again = try session.open(file, as: .preview)
    XCTAssertEqual(session.form(of: again.url), .rendered)
  }

  /// 名前を変えても見せ方は残る。整形できない種類の名前にしたときだけ、コード表示になる。
  func testRenamingKeepsTheFormUnlessTheNewNameCannotBeRendered() throws {
    let session = try renderingSession()
    let document = try session.open(try caseFile("a.md", "# 見出し\n"), as: .pinned)
    let renames: [(name: String, form: DocumentForm)] = [
      ("b.md", .rendered), ("b.txt", .code), ("c.md", .code),
    ]
    for (name, form) in renames {
      let move = PathMove(renaming: document.url.path, to: name)
      let plan = try XCTUnwrap(session.plan(move))
      try RootFiles.move(move)
      session.apply(plan)
      XCTAssertEqual(document.url.lastPathComponent, name)
      XCTAssertEqual(session.items.map(\.form), [form], name)
    }
  }
}
