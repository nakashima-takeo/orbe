import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension SourceControlPaneTests {
  func compose(_ text: String, in field: MessageTextView) {
    field.setMarkedText(
      text, selectedRange: NSRange(location: text.utf16.count, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
  }

  func testCommittingWhileComposingTakesEveryVisibleCharacter() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "edited\n")
    let hosted = host(repo)
    let scm = hosted.scm
    pumpMain(until: { scm.changes.changes.count == 1 }, "変更の行")
    let field = try type("abc", in: hosted)
    compose("かん", in: field)
    XCTAssertEqual(scm.composition, "かん")
    XCTAssertEqual(scm.control.message, "abc", "前提: 変換中の字はメッセージに入っていない")

    let snapshot = scm.commitSnapshot()
    XCTAssertFalse(field.hasMarkedText(), "写しが変換を確定する")
    XCTAssertEqual(scm.control.message, "abcかん")
    XCTAssertTrue(snapshot.state.canCommit)
    snapshot.commit()
    pumpMain(
      until: { scm.control.operations.isEmpty && scm.control.message.isEmpty }, timeout: 20,
      "コミット")
    XCTAssertEqual(repo.git(["log", "-1", "--format=%s"]).stdoutText, "abcかん\n")
  }

  func testOnlyAComposingTextMakesTheCommitPressable() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "edited\n")
    let hosted = host(repo)
    let scm = hosted.scm
    pumpMain(until: { scm.changes.changes.count == 1 }, "変更の行")
    let field = try type("", in: hosted)
    XCTAssertFalse(scm.commitState.canCommit, "前提: 空の欄")

    compose("ろぐいん", in: field)
    XCTAssertEqual(scm.control.message, "")
    XCTAssertTrue(scm.commitState.canCommit)

    compose("", in: field)
    XCTAssertFalse(scm.commitState.canCommit, "変換を取り消した")

    compose("ろぐいん", in: field)
    field.insertText("ログイン", replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertEqual(scm.control.message, "ログイン", "IME の確定")
    scm.control.message = ""
    XCTAssertFalse(scm.commitState.canCommit, "確定した後は、終わった変換の字で押せる姿に残らない")
  }

  func testClosingThePopupWhileComposingKeepsTheComposedText() throws {
    let hosted = host(try TempGitRepo())
    let scm = hosted.scm
    let field = try type("abc", in: hosted)
    compose("かん", in: field)
    XCTAssertEqual(scm.control.message, "abc", "前提: 変換中の字はメッセージに入っていない")

    hosted.pane.commitPopup.toggle()
    XCTAssertEqual(scm.control.message, "abcかん")
  }
}
