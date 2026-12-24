import AppKit
import OrbeEditorCore
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 整形表示が操作なしで取得する外部（`https`）の画像は、文書を開いたときに書かれていたものだけで、ほかは押すまで取得しないこと。
///
/// 壊れると何が起きるか。見ている文書に書き足すだけで、手元の内容が人の操作なしに知らないサーバーへ送られる。または、人が開いた
/// 文書の画像が、1 枚ずつ押すまで出ない。
///
/// 接続が無いことは、後から置いた画像の接続が 2 回届いた時点で確かめる。押した画像と、選んだ文書の画像の接続が届いたことも、同じ時点で、
/// 待たずに確かめる。
@MainActor
final class RenderedRemoteImagesTests: OrbeTestCase {
  /// 接続を数えるサーバーに向けた画像。
  private struct RemoteImage {
    let name: String
    private let server: ConnectionCounter

    init(_ name: String) throws {
      self.name = name
      server = try ConnectionCounter()
    }

    var url: String { "https://127.0.0.1:\(server.port)/a.png" }
    var markdown: String { "\n\n![\(name)](\(url))\n" }
    var isRequested: Bool { server.connections > 0 }
  }

  /// `images` のうち、接続の届いた画像の名前。
  private func requested(_ images: [RemoteImage]) -> [String] {
    images.filter(\.isRequested).map(\.name)
  }

  private func append(_ text: String, to document: EditorDocument) {
    document.surface.selectedRange = NSRange(location: document.text.length, length: 0)
    document.surface.placeView.perform(#selector(NSResponder.insertText(_:)), with: text)
  }

  /// 押すのを待っている画像の枠が、上から `names` になるまで待つ。
  private func waitHeld(
    _ names: [String], in hosted: HostedRendered, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    var held: [String]?
    let isHeld = try waitUntil(10) {
      let found = try hosted.view.run(
        "return [...document.querySelectorAll('[role=button]')].map((frame) => frame.textContent)")
      held = found as? [String]
      return held == names
    }
    XCTAssertTrue(isHeld, "押すのを待つ枠は \(names): \(held ?? [])", file: file, line: line)
  }

  /// 画像 `name` の枠を押し、後から置いた画像の接続が届くまで待つ。
  private func press(
    _ name: String, in hosted: HostedRendered, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let pressed = try hosted.view.run(
      """
      const frame = [...document.querySelectorAll("[role=button]")]
        .find((frame) => frame.textContent === name);
      frame?.click();
      return Boolean(frame);
      """, ["name": name])
    XCTAssertEqual(pressed as? Bool, true, "「\(name)」の枠が在る", file: file, line: line)
    try hosted.awaitLaterImages()
  }

  // MARK: - 開いた後に増えた画像

  /// どの経路で書き換わっても、増えた画像は押すまで要求せず、開いたときに書かれていた画像は枠にならない。
  func testImagesAddedAfterOpeningWaitToBePressed() throws {
    let hosted = try hostRendered()
    let (group, session, pane) = (hosted.tab.group, hosted.session, hosted.pane)
    let written = try RemoteImage("開いたときの図")
    let other = try caseFile("other.md", "ほかの文書\n")
    try hosted.show(try caseFile("a.md", "段落" + written.markdown))
    pumpMain(until: { written.isRequested }, "開いたときに書かれていた画像は、押さなくても出る")

    func current() throws -> EditorDocument { try XCTUnwrap(session.activeDocument) }
    let routes: [(name: String, change: (String) throws -> Void)] = [
      ("見せている間", { self.append($0, to: try current()) }),
      (
        "ほかの文書へ移っている間",
        {
          let document = try current()
          try hosted.show(other)
          self.append($0, to: document)
          pane.activate(document.url)
        }
      ),
      (
        "描画の子プロセスが終わってコード表示になっている間",
        {
          let web = try XCTUnwrap(hosted.view.responder as? WKWebView)
          hosted.view.webViewWebContentProcessDidTerminate(web)
          self.append($0, to: try current())
          hosted.setForm(.rendered)
        }
      ),
      (
        "名前の変更",
        {
          self.append($0, to: try current())
          XCTAssertTrue(group.rename(try current().url, to: "b.md"))
        }
      ),
      (
        "別の連の、書き換えた同じ文書と 1 つになる",
        {
          try session.saveEdited()
          let from = TabGroup(key: TestScratch.caseDir.path, editorSurfaces: session.surfaces)
          let edited = try from.editor.open(try current().url, as: .pinned)
          self.append($0, to: edited)
          group.absorb(from)
          XCTAssertTrue(try current() === edited, "前提: 書き換えた文書が残る")
        }
      ),
    ]
    var added: [RemoteImage] = []
    for (name, change) in routes {
      let image = try RemoteImage(name)
      try change(image.markdown)
      hosted.waitShown()
      added.append(image)
      try waitHeld(added.map(\.name), in: hosted)
    }
    try hosted.awaitLaterImages()
    XCTAssertEqual(requested(added), [])
    for (index, image) in added.enumerated() {
      try press(image.name, in: hosted)
      XCTAssertEqual(requested(added), added[...index].map(\.name), "押した画像だけを要求する")
    }
  }

  /// 復元した時点で書かれていた画像は、操作なしで出る。初めて見せるまでに増えた画像は、人がその文書を選んでも、押すまで要求しない。
  func testARestoredDocumentLoadsOnlyTheImagesItHadWhenRestored() throws {
    let hosted = try hostRendered()
    let session = hosted.session
    let (front, back) = (try RemoteImage("今の文書の図"), try RemoteImage("ほかの文書の図"))
    let added = try RemoteImage("増えた図")
    let files = [
      try caseFile("a.md", "段落" + front.markdown), try caseFile("b.md", "段落" + back.markdown),
    ]
    session.restore(paths: files.map(\.path), active: files[0].path, preview: nil)
    let hidden = try XCTUnwrap(session.documents.last)
    append(added.markdown, to: hidden)
    pumpMain(until: { front.isRequested }, "今の文書の画像が、操作なしで出る")

    hosted.pane.activate(hidden.url)
    hosted.waitShown()
    pumpMain(until: { back.isRequested }, "復元した時点の画像が出る")
    try waitHeld([added.name], in: hosted)
    try hosted.awaitLaterImages()
    XCTAssertFalse(added.isRequested)
    try press(added.name, in: hosted)
    XCTAssertTrue(added.isRequested)
  }

  // MARK: - 人が選んでいない文書

  /// 制御 API が開いた文書では、画像のどの書き方でも、押すまで要求しない。人が一覧で選ぶと、残りの画像が出る。
  func testADocumentOpenedByTheControlAPIWaitsUntilAPersonChoosesIt() throws {
    let hosted = try hostRendered()
    let (plain, candidate) = (try RemoteImage("図"), try RemoteImage("a.png"))
    let (themed, hidden) = (try RemoteImage("明暗の図"), try RemoteImage("出せない図"))
    // `img` は手元の画像か、出せない画像にして、外部の行き先を `source` だけに書く。
    let sources = { (image: RemoteImage) in
      ["light", "dark"].map {
        "<source media=\"(prefers-color-scheme: \($0))\" srcset=\"\(image.url)\">"
      }.joined()
    }
    let url = try caseFile(
      "a.md",
      """
      \(plain.markdown)
      <img srcset="\(candidate.url) 2x">

      <picture>\(sources(themed))<img src="near.png" alt="\(themed.name)"></picture>

      <picture>\(sources(hidden))<img src="http://127.0.0.1:9/a.png" alt="\(hidden.name)"></picture>
      """)
    try hosted.tab.group.openFile(url)
    hosted.waitShown()
    let images = [plain, candidate, themed]
    try waitHeld(images.map(\.name), in: hosted)
    XCTAssertTrue(try hosted.view.text().contains(hidden.name), "出せない画像は代替テキストになる")
    try hosted.awaitLaterImages()
    XCTAssertEqual(requested(images + [hidden]), [])

    try press(plain.name, in: hosted)
    XCTAssertEqual(requested(images + [hidden]), [plain.name])
    hosted.pane.activate(try XCTUnwrap(hosted.session.activeURL))
    try waitHeld([], in: hosted)
    try hosted.awaitLaterImages()
    XCTAssertEqual(requested(images + [hidden]), images.map(\.name))
  }

  /// diff の中で編集して、開いているファイルの一覧に入った文書も、人が選ぶまで要求しない。
  func testADocumentEditedInADiffWaitsUntilAPersonChoosesIt() throws {
    let repo = try TempGitRepo(name: "rendered-remote")
    try repo.write("a.md", "段落\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    let image = try RemoteImage("図")
    try repo.write("a.md", "段落\(image.markdown)")
    let hosted = try hostRendered(root: repo.root)
    let session = hosted.session
    let diff = try session.openDiff(
      EditorDiff.Key(root: repo.root, path: "a.md", kind: .workingTree))
    session.selectScreen(.changes)
    pumpMain(until: { diff.content == .ready }, "diff が出る")
    let document = try XCTUnwrap(diff.document)
    append("足した段落\n", to: document)
    XCTAssertTrue(session.activeDocument === document, "前提: 編集した文書が、一覧の今の文書になる")

    hosted.pane.switchScreen(.files)
    hosted.waitShown()
    try waitHeld([image.name], in: hosted)
    try hosted.awaitLaterImages()
    XCTAssertFalse(image.isRequested)

    hosted.pane.activate(document.url)
    try waitHeld([], in: hosted)
    try hosted.awaitLaterImages()
    XCTAssertTrue(image.isRequested)
  }

  /// 一覧以外の、人が文書を開く入口——エクスプローラー・リンク・検索結果。検索結果はコード表示で開くので、整形表示に替えて見る。
  func testEveryWayAPersonOpensADocumentLoadsItsImages() throws {
    let repo = try TempGitRepo(name: "rendered-remote")
    let hosted = try hostRendered(root: repo.root)
    let pane = hosted.pane
    let entrances: [(name: String, open: (URL) -> Void)] = [
      ("tree", { pane.shell.open($0, .preview) }),
      ("link", { pane.openLink($0.absoluteString) }),
      (
        "search",
        { _ in
          pane.showProjectSearch(seed: nil)
          pane.projectSearch.setPattern("search の段落")
          pane.projectSearch.search()
          pumpMain(until: { pane.projectSearch.phase == .done }, "検索が終わる")
          pane.projectSearch.click(ProjectSearch.RowID(path: "search.md", match: 0))
        }
      ),
    ]
    for (name, open) in entrances {
      let image = try RemoteImage("図")
      try repo.write("\(name).md", "\(name) の段落\(image.markdown)")
      open(repo.url("\(name).md"))
      XCTAssertEqual(hosted.session.activeURL?.lastPathComponent, "\(name).md")
      hosted.setForm(.rendered)
      pumpMain(until: { image.isRequested }, name)
    }
  }

  // MARK: - 枠

  /// リンクの中の枠は、リンクではなく画像として働く。ホバーでは画像の行き先を見せ、押すと画像が出る。リンクは開かず、開いた
  /// 折りたたみは、その後に本文が変わっても閉じない。
  func testPressingAnImageInALinkLoadsItAndLeavesTheRestAsItWas() throws {
    let image = try RemoteImage("リンクの中の図")
    _ = try caseFile("b.md", "リンク先\n")
    let hosted = try hostRendered()
    let (session, view) = (hosted.session, hosted.view)
    let url = try caseFile(
      "a.md",
      """
      <details><summary>折りたたみ</summary>

      [![\(image.name)](\(image.url))](b.md)

      中の字

      </details>

      """)
    try hosted.tab.group.openFile(url)
    hosted.waitShown()
    let document = try XCTUnwrap(session.activeDocument)
    try view.run("document.querySelector('summary').click()")
    try view.waitVisible("中の字")

    try view.run(
      """
      document.querySelector("a [role=button]")
        .dispatchEvent(new MouseEvent("mouseover", { bubbles: true, clientX: 9, clientY: 9 }));
      """)
    pumpMain(
      until: {
        hosted.pane.linkHover?.model.display?.runs.map(\.text).joined() == image.url
      }, "画像の行き先がプレビューに出る")

    try press(image.name, in: hosted)
    XCTAssertTrue(image.isRequested)
    try waitHeld([], in: hosted)
    append("\n足した段落\n", to: document)
    try view.waitVisible("足した段落")
    try view.waitVisible("中の字")
    XCTAssertTrue(session.activeDocument === document, "リンクは開かない")
  }
}
