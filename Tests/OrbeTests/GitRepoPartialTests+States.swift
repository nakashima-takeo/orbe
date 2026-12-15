import CryptoKit
import OrbeEditorCore
import XCTest

@testable import Orbe

/// `GitRepo` 部分操作の状態別テスト——未追跡・`git add -N`（空ファイル含む）・削除ファイル（`.D`・`MD`・`D.`・`DU`）・
/// `core.filemode`・初回コミット前の部分解除。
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

  func testIntentToAddPartialStageAndDiscardIncludingEmptyFileAndTrash() throws {
    let git = try repo.open()
    try repo.write("ita1.txt", "\nline1\nline2\n")
    try repo.write("ita2.txt", "first\nsecond\n")
    try Data().write(to: repo.url("ita-empty.txt"))
    XCTAssertTrue(repo.git(["add", "-N", "ita1.txt", "ita2.txt", "ita-empty.txt"]).isSuccess)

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

    // 0 バイトの git add -N もステージで intent-to-add 印が外れ、通常の空ファイルステージへ移る。
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: "ita-empty.txt", expectedIndex: .intentToAdd,
          expectedWorktree: .digest(try fileDigest("ita-empty.txt")),
          selection: .init(newLines: [0]))))
    XCTAssertTrue(
      repo.git(["diff-files", "--name-only", "--diff-filter=A", "--", "ita-empty.txt"]).stdoutText
        .isEmpty)
    XCTAssertEqual(indexRawBytes("ita-empty.txt"), Data())

    // 一部行破棄は作業ツリーを書き換えて intent-to-add を維持し、全行破棄は index 削除＋ゴミ箱へ移す。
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
    XCTAssertNil(
      runDiscard(
        git,
        GitPartialDiscard(
          path: "ita2.txt", expectedIndex: .intentToAdd,
          expectedWorktree: .digest(try fileDigest("ita2.txt")), selection: .init(newLines: [0]))))
    XCTAssertTrue(repo.git(["ls-files", "-s", "ita2.txt"]).stdoutText.isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: repo.root + "/ita2.txt"))
    let trashed = try XCTUnwrap(GitRepo.trashDirectoryOverride).appendingPathComponent("ita2.txt")
    XCTAssertEqual(try String(contentsOf: trashed, encoding: .utf8), "second\n")
  }

  func testDeletedFileVariantsPartialAndFullStageUnstageAndRestore() throws {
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

    // 残り全行の削除をステージすると index から削除される（D.）。
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: "sub/del.sh", expectedIndex: .blob(oid: indexOid("sub/del.sh")),
          expectedWorktree: .absent, selection: .init(oldLines: [0, 1]))))
    XCTAssertTrue(repo.git(["ls-files", "-s", "sub/del.sh"]).stdoutText.isEmpty)

    // D.（index・作業ツリー双方削除）の一部行解除は作業ツリーを作らず index だけ復活させる（MD）。
    XCTAssertNil(
      runUnstage(
        git,
        GitPartialUnstage(
          path: "sub/del.sh", originalPath: nil, expectedHead: .blob(oid: headOid("sub/del.sh")),
          expectedIndex: .absent, selection: .init(oldLines: [0, 2]))))
    XCTAssertEqual(indexText("sub/del.sh"), "a\nc\n")
    XCTAssertFalse(FileManager.default.fileExists(atPath: repo.root + "/sub/del.sh"))
    XCTAssertTrue(repo.git(["ls-files", "-s", "sub/del.sh"]).stdoutText.hasPrefix("100755 "))

    // 削除を破棄（復元）すると親ディレクトリを作り index mode 0755 で復元する。
    XCTAssertNil(
      runDiscard(
        git,
        GitPartialDiscard(
          path: "sub/del.sh", expectedIndex: .blob(oid: indexOid("sub/del.sh")),
          expectedWorktree: .absent, selection: .init(oldLines: [0, 1]))))
    XCTAssertEqual(try String(contentsOf: repo.url("sub/del.sh"), encoding: .utf8), "a\nc\n")
    let attrs = try FileManager.default.attributesOfItem(atPath: repo.root + "/sub/del.sh")
    XCTAssertEqual(attrs[.posixPermissions] as? Int, 0o755)
    try assertNoPartialTempFiles(in: repo.root + "/sub")

    // DU: index 削除・作業ツリー残存からの一部行解除も index へ復活する。
    XCTAssertTrue(repo.git(["rm", "--cached", "-q", "sub/del.sh"]).isSuccess)
    XCTAssertNil(
      runUnstage(
        git,
        GitPartialUnstage(
          path: "sub/del.sh", originalPath: nil, expectedHead: .blob(oid: headOid("sub/del.sh")),
          expectedIndex: .absent, selection: .init(oldLines: [1]))))
    XCTAssertEqual(indexText("sub/del.sh"), "b\n")
  }

  /// 初回コミット前（unborn HEAD）でも `expectedHead: .absent` で部分解除・全行解除が動作する。
  func testUnstagePartialWorksBeforeFirstCommit() throws {
    let fresh = try TempGitRepo(initialCommit: false)
    try fresh.write("first.txt", "line1\nline2\n")
    let git = try fresh.open()
    let digest = Data(SHA256.hash(data: try Data(contentsOf: fresh.url("first.txt"))))
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: "first.txt", expectedIndex: .absent, expectedWorktree: .digest(digest),
          selection: .init(newLines: [0, 1]))))

    let oid1 = fresh.git(["rev-parse", ":first.txt"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)
    XCTAssertNil(
      runUnstage(
        git,
        GitPartialUnstage(
          path: "first.txt", originalPath: nil, expectedHead: .absent,
          expectedIndex: .blob(oid: oid1), selection: .init(newLines: [1]))))
    XCTAssertEqual(fresh.git(["cat-file", "blob", ":first.txt"]).stdoutText, "line1\n")

    let oid2 = fresh.git(["rev-parse", ":first.txt"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)
    XCTAssertNil(
      runUnstage(
        git,
        GitPartialUnstage(
          path: "first.txt", originalPath: nil, expectedHead: .absent,
          expectedIndex: .blob(oid: oid2), selection: .init(newLines: [0]))))
    XCTAssertTrue(fresh.git(["ls-files", "-s", "first.txt"]).stdoutText.isEmpty)
  }
}
