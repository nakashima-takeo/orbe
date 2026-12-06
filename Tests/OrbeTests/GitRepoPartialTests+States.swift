import OrbeEditorCore
import XCTest

@testable import Orbe

/// `GitRepo` 部分操作の状態別テスト——未追跡・`git add -N`・削除ファイル（`.D`・`MD`・`D.`・`DU`）・
/// `core.filemode` と `core.autocrlf`。
extension GitRepoPartialTests {
  func testUntrackedPartialStageUnstageAndDiscard() throws {
    let git = try repo.open()
    try repo.write("new.sh", "#!/bin/sh\necho a\necho b\n")
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: repo.root + "/new.sh")

    // 未追跡の 1 行目・2 行目だけステージ（実行権限 100755 を引き継ぐ）。
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: "new.sh", expectedIndex: .absent,
          expectedWorktree: .digest(try fileDigest("new.sh")),
          selection: .init(newLines: [0, 1]))))
    XCTAssertEqual(indexText("new.sh"), "#!/bin/sh\necho a\n")
    XCTAssertTrue(repo.git(["ls-files", "-s", "new.sh"]).stdoutText.hasPrefix("100755 "))

    // 新規追加の全行を解除すると index から外れて未追跡へ戻る。
    XCTAssertNil(
      runUnstage(
        git,
        GitPartialUnstage(
          path: "new.sh", originalPath: nil, expectedHead: .absent,
          expectedIndex: .blob(oid: indexOid("new.sh")), selection: .init(newLines: [0, 1]))))
    XCTAssertTrue(repo.git(["ls-files", "-s", "new.sh"]).stdoutText.isEmpty)

    // core.filemode=false なら実行権限付き未追跡でも 100644 でステージする。
    XCTAssertTrue(repo.git(["config", "core.filemode", "false"]).isSuccess)
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: "new.sh", expectedIndex: .absent,
          expectedWorktree: .digest(try fileDigest("new.sh")),
          selection: .init(newLines: [0]))))
    XCTAssertTrue(repo.git(["ls-files", "-s", "new.sh"]).stdoutText.hasPrefix("100644 "))
    XCTAssertTrue(repo.git(["rm", "--cached", "-f", "-q", "new.sh"]).isSuccess)
    XCTAssertTrue(repo.git(["config", "core.filemode", "true"]).isSuccess)

    // 未追跡の一部行破棄は残り行で書き換え、全行破棄はゴミ箱へ移す。
    XCTAssertNil(
      runDiscard(
        git,
        GitPartialDiscard(
          path: "new.sh", expectedIndex: .absent,
          expectedWorktree: .digest(try fileDigest("new.sh")), selection: .init(newLines: [1]))))
    XCTAssertEqual(
      try String(contentsOf: repo.url("new.sh"), encoding: .utf8), "#!/bin/sh\necho b\n")
    XCTAssertNil(
      runDiscard(
        git,
        GitPartialDiscard(
          path: "new.sh", expectedIndex: .absent,
          expectedWorktree: .digest(try fileDigest("new.sh")), selection: .init(newLines: [0, 1]))))
    XCTAssertFalse(FileManager.default.fileExists(atPath: repo.root + "/new.sh"))
    let trashed = try XCTUnwrap(GitRepo.trashDirectoryOverride).appendingPathComponent("new.sh")
    XCTAssertEqual(try String(contentsOf: trashed, encoding: .utf8), "#!/bin/sh\necho b\n")
  }

  func testIntentToAddPartialStageAndDiscard() throws {
    let git = try repo.open()
    try repo.write("ita1.txt", "\nline1\nline2\n")
    try repo.write("ita2.txt", "first\nsecond\n")
    XCTAssertTrue(repo.git(["add", "-N", "ita1.txt", "ita2.txt"]).isSuccess)
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: "ita1.txt", expectedIndex: .intentToAdd,
          expectedWorktree: .digest(try fileDigest("ita1.txt")),
          selection: .init(newLines: [0, 1]))))
    XCTAssertEqual(indexText("ita1.txt"), "\nline1\n")
    XCTAssertTrue(
      repo.git(["diff-files", "--name-only", "--diff-filter=A", "--", "ita1.txt"]).stdoutText
        .isEmpty)

    // 一部行破棄は作業ツリーを書き換えて intent-to-add を維持する。
    XCTAssertNil(
      runDiscard(
        git,
        GitPartialDiscard(
          path: "ita2.txt", expectedIndex: .intentToAdd,
          expectedWorktree: .digest(try fileDigest("ita2.txt")), selection: .init(newLines: [0]))))
    XCTAssertEqual(try String(contentsOf: repo.url("ita2.txt"), encoding: .utf8), "second\n")
    XCTAssertFalse(
      repo.git(["diff-files", "--name-only", "--diff-filter=A", "--", "ita2.txt"]).stdoutText
        .isEmpty)
    // 全行破棄は index から CAS 削除してゴミ箱へ移す。
    XCTAssertNil(
      runDiscard(
        git,
        GitPartialDiscard(
          path: "ita2.txt", expectedIndex: .intentToAdd,
          expectedWorktree: .digest(try fileDigest("ita2.txt")), selection: .init(newLines: [0]))))
    XCTAssertTrue(repo.git(["ls-files", "-s", "ita2.txt"]).stdoutText.isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: repo.root + "/ita2.txt"))
  }

  func testDeletedFileVariantsMDAndDUPartialStageUnstageAndRestore() throws {
    try repo.write("sub/del.sh", "a\nb\nc\n")
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: repo.root + "/sub/del.sh")
    XCTAssertTrue(repo.git(["add", "sub/del.sh"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "del"]).isSuccess)
    // MD: ステージ済み変更後に親ディレクトリごと削除。
    try repo.write("sub/del.sh", "A\nb\nc\n")
    XCTAssertTrue(repo.git(["add", "sub/del.sh"]).isSuccess)
    try FileManager.default.removeItem(atPath: repo.root + "/sub")

    let git = try repo.open()
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: "sub/del.sh", expectedIndex: .blob(oid: indexOid("sub/del.sh")),
          expectedWorktree: .absent, selection: .init(oldLines: [0]))))
    XCTAssertEqual(indexText("sub/del.sh"), "b\nc\n")

    // 残り行の削除を破棄（復元）すると親ディレクトリを作り 0755 で復元する。
    XCTAssertNil(
      runDiscard(
        git,
        GitPartialDiscard(
          path: "sub/del.sh", expectedIndex: .blob(oid: indexOid("sub/del.sh")),
          expectedWorktree: .absent, selection: .init(oldLines: [0, 1]))))
    XCTAssertEqual(try String(contentsOf: repo.url("sub/del.sh"), encoding: .utf8), "b\nc\n")
    let attrs = try FileManager.default.attributesOfItem(atPath: repo.root + "/sub/del.sh")
    XCTAssertEqual(attrs[.posixPermissions] as? Int, 0o755, "削除復元でも index mode 100755 を復元する")

    // DU: index から削除し作業ツリーに残したファイルから、HEAD の一部行だけを解除（index 復活）。
    XCTAssertTrue(repo.git(["rm", "--cached", "-q", "sub/del.sh"]).isSuccess)
    XCTAssertNil(
      runUnstage(
        git,
        GitPartialUnstage(
          path: "sub/del.sh", originalPath: nil, expectedHead: .blob(oid: headOid("sub/del.sh")),
          expectedIndex: .absent, selection: .init(oldLines: [0, 2]))))
    XCTAssertEqual(indexText("sub/del.sh"), "a\nc\n")
    XCTAssertTrue(repo.git(["ls-files", "-s", "sub/del.sh"]).stdoutText.hasPrefix("100755 "))
  }
}
