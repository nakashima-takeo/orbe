import AppKit
import OrbeEditorCore
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

@MainActor
final class RenderedRemoteImagesTests: OrbeTestCase {

  func testImagesAddedAfterOpeningWaitToBePressed() throws {
    let hosted = try hostRendered()
    let (faces, session, pane) = (hosted.tab.faces, hosted.session, hosted.pane)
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
          XCTAssertTrue(faces.rename(try current().url, to: "b.md"))
        }
      ),
      (
        "別の連の、書き換えた同じ文書と 1 つになる",
        {
          try session.saveEdited()
          let from = LoneTab(cwd: TestScratch.caseDir.path, editorSurfaces: session.surfaces).faces
          let edited = try from.editor.open(try current().url, as: .pinned)
          self.append($0, to: edited)
          faces.absorb(from)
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

  func testADocumentOpenedByTheControlAPIWaitsUntilAPersonChoosesIt() throws {
    let hosted = try hostRendered()
    let (plain, candidate) = (try RemoteImage("図"), try RemoteImage("a.png"))
    let (themed, hidden) = (try RemoteImage("明暗の図"), try RemoteImage("出せない図"))
    let nested = try RemoteImage("入れ子の図")
    let sources = { (image: RemoteImage) in
      image.source(for: "light") + image.source(for: "dark")
    }
    let url = try caseFile(
      "a.md",
      """
      \(plain.markdown)
      <img srcset="\(candidate.url) 2x">

      <picture>\(sources(themed))<img src="\(themed.url)" alt="\(themed.name)"></picture>

      <picture><picture><img src="\(nested.url)" alt="\(nested.name)"></picture></picture>

      <picture>\(sources(hidden))<img src="http://127.0.0.1:9/a.png" alt="\(hidden.name)"></picture>
      """)
    try hosted.tab.faces.openFile(url)
    hosted.waitShown()
    let images = [plain, candidate, themed, nested]
    try waitHeld(images.map(\.name), in: hosted)
    XCTAssertTrue(try hosted.view.text().contains(hidden.name), "出せない画像は代替テキストになる")
    try hosted.awaitLaterImages()
    XCTAssertEqual(requested(images + [hidden]), [])

    try press(nested.name, in: hosted)
    XCTAssertEqual(requested(images + [hidden]), [nested.name])
    hosted.pane.activate(try XCTUnwrap(hosted.session.activeURL))
    try waitHeld([], in: hosted)
    try hosted.awaitLaterImages()
    XCTAssertEqual(requested(images + [hidden]), images.map(\.name))
  }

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

  func testPressingAnImageInALinkLoadsItAndLeavesTheRestAsItWas() throws {
    let (dark, light) = (try RemoteImage("暗い外観の図"), try RemoteImage("リンクの中の図"))
    _ = try caseFile("b.md", "リンク先\n")
    let hosted = try hostRendered()
    hosted.window.appearance = NSAppearance(named: .darkAqua)
    let (session, view) = (hosted.session, hosted.view)
    let sources = light.source(for: "light") + dark.source(for: "dark")
    let url = try caseFile(
      "a.md",
      """
      <details><summary>折りたたみ</summary>

      <a href="b.md"><picture>\(sources)<img src="\(light.url)" alt="\(light.name)"></picture></a>

      中の字

      </details>

      """)
    try hosted.tab.faces.openFile(url)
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
        hosted.pane.linkHover?.model.display?.runs.map(\.text).joined() == dark.url
      }, "今の外観で要求する行き先がプレビューに出る")

    try press(light.name, in: hosted)
    XCTAssertEqual(requested([dark, light]), [dark.name])
    try waitHeld([], in: hosted)
    append("\n足した段落\n", to: document)
    try view.waitVisible("足した段落")
    try view.waitVisible("中の字")
    XCTAssertTrue(session.activeDocument === document, "リンクは開かない")
  }
}
