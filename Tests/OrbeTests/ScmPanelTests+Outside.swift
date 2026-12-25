import OrbeTestSupport
import XCTest

@testable import Orbe

extension ScmPanelTests {
  func testPressingAgainRightAfterAFailedCommitCountsOnlyTheStageItWrote() throws {
    let actions: [(SourceControl.Kind, (ScmPanel) -> Void)] = [
      (.commit, { $0.commitSnapshot().commit() }),
      (.commitAndPush, { $0.commitSnapshot().commitAndPush() }),
    ]
    for (kind, act) in actions {
      let name = "\(kind)"
      try freshRepo(addingOrigin: kind == .commitAndPush)
      try repo.write("a.txt", "edited\n")
      try repo.write("secret.env", "token\n")
      show(until: { $0.changes.staged.isEmpty && $0.changes.changes.count == 2 }, "\(name): 行")
      panel.control.message = "m"
      XCTAssertTrue(repo.git(["add", "secret.env"]).isSuccess)
      let (head, status) = (repo.head(), repo.git(["status", "--porcelain"]).stdoutText)
      var rowsWereBehind = false
      pressRightAfter(
        name, first: act,
        then: {
          rowsWereBehind = $0.changes.staged.isEmpty
          act($0)
        })
      XCTAssertTrue(rowsWereBehind, "\(name): 前提: 行は外のステージにまだ追いついていない")
      XCTAssertEqual(panel.control.failure?.cause, .git(.contentMismatch), name)
      XCTAssertEqual(repo.head(), head, name)
      XCTAssertEqual(repo.git(["status", "--porcelain"]).stdoutText, status, name)
    }

    for (kind, act) in actions {
      let name = "hook \(kind)"
      try freshRepo(addingOrigin: kind == .commitAndPush)
      try repo.write("a.txt", "edited\n")
      try repo.write(".git/hooks/pre-commit", "#!/bin/sh\n[ -e .git/allow ]\n")
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: repo.root + "/.git/hooks/pre-commit")
      show(until: { $0.changes.staged.isEmpty && $0.changes.changes.count == 1 }, "\(name): 行")
      panel.control.message = "m"
      let repo = self.repo!
      pressRightAfter(
        name, first: act,
        then: {
          XCTAssertTrue(
            FileManager.default.createFile(atPath: repo.root + "/.git/allow", contents: nil))
          act($0)
        })
      XCTAssertNil(panel.control.failure, "\(name): 自分のステージを数えて通る")
      XCTAssertEqual(
        repo.git(["show", "--name-only", "--format=", "HEAD"]).stdoutText, "a.txt\n", name)
    }
  }

  func testMenuItemsChosenAfterAnOutsideCommitWhileTheMenuIsOpenAreRefused() throws {
    let actions: [(String, (ScmCommitSnapshot) -> Void)] = [
      ("amend", { $0.amend() }), ("commitAndPush", { $0.commitAndPush() }),
      ("undo", { $0.undoLastCommit() }),
    ]
    for (name, act) in actions {
      try freshRepo(addingOrigin: name == "commitAndPush")
      try repo.write("a.txt", "edited\n")
      try repo.write("z.txt", "agent\n")
      show(until: { $0.changes.staged.isEmpty && $0.changes.changes.count == 2 }, "\(name): 行")
      panel.control.message = "m"
      let menu = panel.commitSnapshot()
      XCTAssertTrue(repo.git(["add", "z.txt"]).isSuccess)
      XCTAssertTrue(repo.git(["commit", "-qm", "agent"]).isSuccess)
      let (head, status) = (repo.head(), repo.git(["status", "--porcelain"]).stdoutText)
      pumpMain(
        until: { self.panel.changes.head == head && self.panel.changes.changes.count == 1 },
        "\(name): 行が外のコミットに追いつく")
      act(menu)
      idle("\(name): 書き込み")
      XCTAssertEqual(panel.control.failure?.cause, .git(.contentMismatch), name)
      XCTAssertEqual(repo.head(), head, name)
      XCTAssertEqual(repo.git(["status", "--porcelain"]).stdoutText, status, name)
    }
  }
}
