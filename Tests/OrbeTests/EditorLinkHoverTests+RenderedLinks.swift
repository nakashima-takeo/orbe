import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 整形表示のリンク——コード本文と同じ安全の判定を通り、相対の行き先は作業ツリーの文書と見出しを開く。
///
/// 壊れると何が起きるか。見えている字と違う行き先のファイルが、確認なしに別のアプリで開く。文書の間を行き来できない。
extension EditorLinkHoverTests {
  func testRenderedLinksPassTheSameSafetyJudgment() throws {
    let folder = TestScratch.caseDir
    _ = try caseFile("shortcut.webloc", "<plist/>")
    let archive = folder.appendingPathComponent("archive.zip")
    try Data([0x50, 0x4B, 0x03, 0x04, 0x00, 0x00]).write(to: archive)
    let url = try caseFile(
      "a.md",
      """
      [説明書](shortcut.webloc)

      [資料](archive.zip)

      <a href="https://example.com/\u{200B}spoof">公式</a>
      """)
    let hosted = try hostRendered()
    let document = try hosted.show(url)

    func sheet(after text: String) throws -> AlertSheetContent {
      try hosted.press(link: text)
      pumpMain(until: { hosted.window.attachedSheet != nil }, "「\(text)」のシートが出る")
      return try dismissAlertSheet(on: hosted.window, context: text)
    }
    let refused = try sheet(after: "説明書")
    XCTAssertTrue(
      refused.labels.contains(L10n.string(.linkBlockedUnsafeFile, .ja)), "\(refused.labels)")

    let asked = try sheet(after: "資料")
    XCTAssertTrue(
      asked.labels.contains(L10n.string(.linkConfirmTitleEditor, .ja)), "\(asked.labels)")
    let resolved = try XCTUnwrap(realpath(archive.path, nil))
    defer { free(resolved) }
    XCTAssertEqual(asked.targetText, String(cString: resolved), "開く実体を見せる")

    let invisible = try sheet(after: "公式")
    XCTAssertTrue(
      invisible.labels.contains(L10n.string(.linkBlockedUnsafeCharacters, .ja)),
      "\(invisible.labels)")
    XCTAssertEqual(invisible.targetText, "https://example.com/\\u{200B}spoof")
    XCTAssertTrue(hosted.session.activeDocument === document, "今の文書は替わらない")
  }

  /// プレビューに出るのは、見えている字ではなく行き先。web の行き先は正規化した URL を出すので、似た字で綴った偽の host を
  /// 見分けられる。相対の行き先と見出しは、書かれた字で読める。ただし、デコードすると URL に見える行き先は、手元のファイルを
  /// 開くリンクが web へ行くように見えるので、書かれたまま出す。リンクから外れると消える。
  func testRenderedLinkHoverShowsWhereTheLinkGoes() throws {
    let links = [
      ("[https://example.com/shown](https://example.com/actual)", "https://example.com/actual"),
      ("<a href=\"https://\u{0430}pple.com/\">apple.com</a>", "https://xn--pple-43d.com/"),
      ("[見せ方](rendered.md#見せ方)", "rendered.md#見せ方"),
      ("[見出し](#見出し)", "#見出し"),
      ("[公式](https%3A//apple.com/setup.html)", "https%3A//apple.com/setup.html"),
      ("[公式](%20https%3A//apple.com/setup.html)", "%20https%3A//apple.com/setup.html"),
    ]
    let hosted = try hostRendered()
    try hosted.show(
      try caseFile("a.md", links.map(\.0).joined(separator: "\n\n") + "\n\nリンクの無い段落\n"))
    func point(atParagraph index: Int) throws {
      try hosted.view.run(
        """
        const paragraph = document.querySelectorAll("p")[index];
        const element = paragraph.querySelector("a") ?? paragraph;
        const box = element.getBoundingClientRect();
        element.dispatchEvent(new MouseEvent("mouseover", {
          bubbles: true, clientX: box.left + 4, clientY: box.top + 4,
        }));
        """, ["index": index])
    }
    for (index, (link, destination)) in links.enumerated() {
      try point(atParagraph: index)
      pumpMain(
        until: { visibleHoverText(hosted.pane) == destination },
        "\(link): \(String(describing: visibleHoverText(hosted.pane)))")
    }
    try point(atParagraph: links.count)
    pumpMain(until: { visibleHoverText(hosted.pane) == nil }, "リンクから外れると消える")
  }

  /// 見出しの名前は GitHub と同じ規則（小文字にし、記号を除き、空白を `-` に替え、同じ名前には番号を付ける）。
  func testRenderedRelativeLinksOpenTheWorktreeDocumentAtTheHeading() throws {
    let repo = try TempGitRepo(name: "rendered-links")
    let filler = (1...40).map { "段落 \($0)\n" }.joined(separator: "\n")
    try repo.write(
      "docs/a.md",
      """
      [となり](other.md)

      [となりの見出し](other.md#read-me-2-回目-1)

      [ルート](/top.md)

      """)
    try repo.write(
      "docs/other.md",
      "# Other\n\n## Read me! (2 回目)\n\n\(filler)\n## Read me! (2 回目)\n\n着いた所\n\n\(filler)")
    try repo.write("top.md", "# Top\n")
    let hosted = try hostRendered(root: repo.root)
    let (view, session) = (hosted.view, hosted.session)
    let start = try hosted.show(repo.url("docs/a.md"))
    let other = repo.url("docs/other.md").resolvingSymlinksInPath()

    try hosted.press(link: "となり")
    pumpMain(until: { session.activeURL == other }, "文書のフォルダから辿る")
    hosted.waitShown()
    XCTAssertGreaterThan(try XCTUnwrap(view.top(of: "着いた所")), 1000, "見出しの指定が無ければ先頭")

    session.setForm(.code, of: other)
    session.activate(start)
    hosted.waitShown()
    try hosted.press(link: "となりの見出し")
    pumpMain(until: { session.activeURL == other }, "見出しつきの行き先を開く")
    hosted.waitShown()
    let top = try XCTUnwrap(view.top(of: "着いた所"))
    XCTAssertTrue((0...100).contains(top), "見出しが上端に来る: 本文の始まりは \(top)")

    session.activate(start)
    hosted.waitShown()
    try hosted.press(link: "ルート")
    pumpMain(
      until: { session.activeURL == repo.url("top.md").resolvingSymlinksInPath() },
      "作業ツリーのルートから辿る")
  }

  /// 見出しの名前に残るのは、文字・数字・空白・`-`・絵文字をつなぐ見えない字だけで、画像は字を持たない。`#` だけの行き先は、
  /// 名前が空になる見出しが在っても、文書の先頭。
  func testRenderedHeadingLinksMoveWithinTheDocument() throws {
    let filler = (1...40).map { "段落 \($0)\n" }.joined(separator: "\n")
    let headings = [
      ("読む 所", "読む-所-1"), ("① 概要", "-概要"), ("👨\u{200D}💻 開発", "\u{200D}-開発"),
      ("導入 ![図](missing.png)", "導入-"),
    ]
    let links = headings.enumerated().map { "[リンク \($0)](#\($1.1))\n" }
    let sections = headings.enumerated().map { "## \($1.0)\n\n着いた所 \($0)\n\n\(filler)" }
    let hosted = try hostRendered()
    let document = try hosted.show(
      try caseFile(
        "a.md",
        (links + ["[先頭へ](#)\n", "## 読む 所\n\n\(filler)", "## 🎉\n\n\(filler)"] + sections)
          .joined(separator: "\n")))
    for (index, (heading, _)) in headings.enumerated() {
      try hosted.press(link: "リンク \(index)")
      let isAtTop = try waitUntil(10) {
        (0...100).contains(try XCTUnwrap(hosted.view.top(of: "着いた所 \(index)")))
      }
      XCTAssertTrue(isAtTop, "「\(heading)」が上端に来る")
    }
    try hosted.press(link: "先頭へ")
    try hosted.view.wait(
      until: "return document.scrollingElement.scrollTop === 0", "文書の先頭へ動く")
    XCTAssertTrue(hosted.session.activeDocument === document)
  }
}
