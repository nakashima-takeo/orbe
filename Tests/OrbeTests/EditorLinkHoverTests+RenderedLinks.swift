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
    XCTAssertEqual(asked.targetText, GitWorktreeRoot.normalizedPath(archive.path), "開く実体を見せる")

    let invisible = try sheet(after: "公式")
    XCTAssertTrue(
      invisible.labels.contains(L10n.string(.linkBlockedUnsafeCharacters, .ja)),
      "\(invisible.labels)")
    XCTAssertEqual(invisible.targetText, "https://example.com/\\u{200B}spoof")
    XCTAssertTrue(hosted.session.activeDocument === document, "今の文書は替わらない")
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

  func testRenderedHeadingLinksMoveWithinTheDocument() throws {
    let filler = (1...40).map { "段落 \($0)\n" }.joined(separator: "\n")
    let url = try caseFile(
      "a.md",
      "[下へ](#読む-所-1)\n\n## 読む 所\n\n\(filler)\n## 読む 所\n\n着いた所\n\n\(filler)")
    let hosted = try hostRendered()
    let document = try hosted.show(url)
    try hosted.press(link: "下へ")
    try hosted.view.wait(until: "return document.scrollingElement.scrollTop > 0", "見出しへ動く")
    let top = try XCTUnwrap(hosted.view.top(of: "着いた所"))
    XCTAssertTrue((0...100).contains(top), "見出しが上端に来る: 本文の始まりは \(top)")
    XCTAssertTrue(hosted.session.activeDocument === document)
  }
}
