import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension SourceControlPaneTests {
  private static let upArrow = String(UnicodeScalar(NSEvent.SpecialKey.upArrow.rawValue)!)

  func testCommandUpInTheListOpensThePopupAndACommitClosesItBackToTheList() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "edited\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    try repo.write("b.txt", "new\n")
    let hosted = host(repo, showsPanel: false)
    let pane = hosted.pane
    let popup = pane.commitPopup
    pane.switchScreen(.changes)
    let list = pane.scmList.list
    pumpMain(until: { hosted.window.firstResponder === list }, "前提: 変更の列にフォーカス")
    hosted.scm.select(.file(.changes, "b.txt"))

    XCTAssertTrue(pane.performKeyEquivalent(with: .key(Self.upArrow)))
    XCTAssertTrue(popup.isOpen, "ファイル行からでも開く")
    pumpMain(until: { self.messageFieldHasFocus(hosted) }, "メッセージ欄にフォーカス")

    let field = try type("subject", in: hosted)
    field.keyDown(with: .key("\r", []))
    pumpMain(until: { hosted.scm.control.operations.isEmpty }, timeout: 20, "コミット")
    XCTAssertEqual(repo.git(["log", "-1", "--format=%s"]).stdoutText, "subject\n")
    XCTAssertFalse(
      popup.isOpen,
      "操作の列が空になった時点で閉じている（この時点で閉じないなら、testUndoingTheLastCommitKeepsThePopupOpen の「開いたまま」は、閉じる前を見ているだけになる）"
    )
    pumpMain(until: { hosted.window.firstResponder === list }, "フォーカスは変更の列へ戻る")
  }

  func testUndoingTheLastCommitKeepsThePopupOpen() throws {
    let repo = try TempGitRepo()
    let first = repo.head()
    try repo.write("b.txt", "b\n")
    XCTAssertTrue(repo.git(["add", "b.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "second"]).isSuccess)
    let hosted = host(repo)
    let scm = hosted.scm
    let popup = hosted.pane.commitPopup
    pumpMain(until: { scm.commitState.canUndo }, "前提: 取り消せる")

    popup.toggleMenu()
    popup.menu.commit(ScmCommitPopup.MenuItem.undo)
    pumpMain(
      until: { scm.control.operations.isEmpty && repo.head() == first }, timeout: 20, "取り消す")
    XCTAssertTrue(popup.isOpen, "取り消しでは閉じない")
  }

  func testClosingThePopupKeepsTheFailure() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "edited\n")
    let hook = repo.dir.appendingPathComponent(".git/hooks/pre-commit")
    try Data("#!/bin/sh\nexit 1\n".utf8).write(to: hook)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
    let hosted = host(repo)
    let control = hosted.scm.control
    let popup = hosted.pane.commitPopup
    let field = try type("subject", in: hosted)
    pumpMain(until: { hosted.scm.commitState.canCommit }, "前提: コミットが押せる")

    field.keyDown(with: .key("\r", []))
    pumpMain(until: { control.operations.isEmpty }, timeout: 20, "失敗するコミット")
    XCTAssertEqual(control.failure?.kind, .commit)
    XCTAssertTrue(popup.isOpen, "失敗では閉じない")
    popup.toggle()
    XCTAssertEqual(control.failure?.kind, .commit, "閉じてもコミットの失敗は残る")

    popup.open()
    hosted.scm.pull()
    pumpMain(until: { control.operations.isEmpty }, timeout: 20, "upstream の無いプル")
    XCTAssertEqual(control.failure?.kind, .pull, "前提: プルの失敗")
    popup.toggle()
    XCTAssertEqual(control.failure?.kind, .pull, "プルの失敗は閉じても残る")
  }

  func testTheMenuStartsWithNothingChosenAndEscapeClosesOnlyTheMenu() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "edited\n")
    let hosted = host(repo)
    let scm = hosted.scm
    let popup = hosted.pane.commitPopup
    let rows = popup.menu.list.list
    pumpMain(
      until: { self.messageFieldHasFocus(hosted) && scm.commitState.canAmend },
      "前提: 欄にフォーカスがあり、amend できる")

    popup.toggleMenu()
    pumpMain(until: { hosted.window.firstResponder === rows }, "行の列にフォーカス")
    nextTurn()
    XCTAssertTrue(popup.isOpen, "行の列へ移っても開いたまま")

    deliverKeyDown(.key("\r", []), to: hosted.window)
    XCTAssertTrue(scm.control.operations.isEmpty, "何も選んでいない ↵ は何も起こさない")
    XCTAssertTrue(popup.menu.isOpen)

    deliverKeyDown(.key("\u{1b}", []), to: hosted.window)
    XCTAssertFalse(popup.menu.isOpen)
    pumpMain(until: { self.messageFieldHasFocus(hosted) }, "メッセージ欄へ戻る")
    nextTurn()
    XCTAssertTrue(popup.isOpen, "esc はメニューだけを閉じる")

    deliverKeyDown(.key("\u{1b}", []), to: hosted.window)
    nextTurn()
    XCTAssertFalse(popup.isOpen, "欄の esc はポップアップを閉じる（「esc はメニューだけを閉じる」と同じ時点で確かめる対）")
  }
}
