import CryptoKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `GitRepo` 部分操作の境界条件・安全検査・並行競合テスト——末尾改行なし・空ファイル・UTF-8 BOM・
/// NFD パス・競合/対象外/期待不一致・途中外部 index/作業ツリー書き換え・`index.lock`・文言写像。
extension GitRepoPartialTests {
  func testNoTrailingNewlineEmptyFileAndUTF8BOM() throws {
    let git = try repo.open()
    let bom = Data([0xEF, 0xBB, 0xBF])

    // 末尾改行なし + BOM 付きファイルの 0 行目へ挿入を部分ステージしても BOM が 2 行目へ二重混入しない。
    try (bom + Data("a\nb".utf8)).write(to: repo.url("bom.txt"))
    XCTAssertTrue(repo.git(["add", "bom.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "bom"]).isSuccess)
    try (bom + Data("head\na\nB".utf8)).write(to: repo.url("bom.txt"))

    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: "bom.txt", expectedIndex: .blob(oid: indexOid("bom.txt")),
          expectedWorktree: .digest(try fileDigest("bom.txt")),
          selection: .init(newLines: [0]))))
    XCTAssertEqual(indexRawBytes("bom.txt"), bom + Data("head\na\nb".utf8))

    // 未追跡の BOM 付きファイルの 1 行目だけ破棄しても BOM が消えない。
    try (bom + Data("first\nsecond\n".utf8)).write(to: repo.url("u-bom.txt"))
    XCTAssertNil(
      runDiscard(
        git,
        GitPartialDiscard(
          path: "u-bom.txt", expectedIndex: .absent,
          expectedWorktree: .digest(try fileDigest("u-bom.txt")),
          selection: .init(newLines: [0]))))
    XCTAssertEqual(try Data(contentsOf: repo.url("u-bom.txt")), bom + Data("second\n".utf8))

    // 0 バイト空ファイル: 未追跡ステージ → 解除、および空ファイルへの行追加ステージ。
    try Data().write(to: repo.url("empty.txt"))
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: "empty.txt", expectedIndex: .absent,
          expectedWorktree: .digest(try fileDigest("empty.txt")),
          selection: .init(newLines: [0]))))
    XCTAssertEqual(indexRawBytes("empty.txt"), Data())
    try repo.write("empty.txt", "one\ntwo\n")
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: "empty.txt", expectedIndex: .blob(oid: indexOid("empty.txt")),
          expectedWorktree: .digest(try fileDigest("empty.txt")),
          selection: .init(newLines: [0]))))
    XCTAssertEqual(indexRawBytes("empty.txt"), Data("one\n".utf8))
  }

  func testNFDPathNormalizesToNFCOnUntrackedCreateWhenPrecomposeUnicodeIsEnabled() throws {
    XCTAssertTrue(repo.git(["config", "core.precomposeunicode", "true"]).isSuccess)
    let nfd = "\u{304B}\u{3099}.txt"
    let nfc = "\u{304C}.txt"
    try repo.write(nfd, "one\ntwo\n")

    let git = try repo.open()
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: nfd, expectedIndex: .absent,
          expectedWorktree: .digest(try fileDigest(nfd)),
          selection: .init(newLines: [0]))))
    // index が NFC で登録され、status が AM <NFD> と ?? <NFC> に分裂しない。
    let lsRaw = repo.git(["ls-files", "-s", "-z"]).stdout
    XCTAssertTrue(
      lsRaw.range(of: Data(nfc.utf8)) != nil, "index に NFC バイト列で登録される")
    let statusOut = repo.git(["status", "--porcelain"]).stdoutText
    XCTAssertFalse(statusOut.contains("??"), "未追跡へ分裂しない: \(statusOut)")
    XCTAssertEqual(indexText(nfc), "one\n")
  }

  func testUnsupportedTypesConflictsAndInitialMismatchAreRejectedWithoutTouchingState() throws {
    try repo.addSubmodule("sub")
    try Data([0xFF, 0xFE, 0x00]).write(to: repo.url("bin.dat"))
    XCTAssertTrue(repo.git(["add", "bin.dat"]).isSuccess)
    try FileManager.default.createSymbolicLink(
      atPath: repo.root + "/link.txt", withDestinationPath: "a.txt")

    let git = try repo.open()
    // サブモジュール → .unsupportedForPartial
    XCTAssertEqual(
      runStage(
        git,
        GitPartialStage(
          path: "sub", expectedIndex: .absent, expectedWorktree: .absent,
          selection: .init(newLines: [0]))),
      .unsupportedForPartial)
    // シンボリックリンク → .unsupportedForPartial
    XCTAssertEqual(
      runStage(
        git,
        GitPartialStage(
          path: "link.txt", expectedIndex: .absent, expectedWorktree: .absent,
          selection: .init(newLines: [0]))),
      .unsupportedForPartial)
    // 非 UTF-8 → .unsupportedForPartial
    XCTAssertEqual(
      runStage(
        git,
        GitPartialStage(
          path: "bin.dat", expectedIndex: .blob(oid: indexOid("bin.dat")),
          expectedWorktree: .digest(try fileDigest("bin.dat")), selection: .init(newLines: [0]))),
      .unsupportedForPartial)
    // 期待不一致 → .contentMismatch
    try repo.write("a.txt", "changed\n")
    XCTAssertEqual(
      runStage(
        git,
        GitPartialStage(
          path: "a.txt", expectedIndex: .blob(oid: "0000000000000000000000000000000000000000"),
          expectedWorktree: .digest(try fileDigest("a.txt")),
          selection: .init(oldLines: [0], newLines: [0]))),
      .contentMismatch)

    // 競合中（unmerged）→ .conflictsRemain
    XCTAssertTrue(repo.git(["checkout", "-qb", "other"]).isSuccess)
    try repo.write("a.txt", "other\n")
    XCTAssertTrue(repo.git(["commit", "-qam", "other"]).isSuccess)
    XCTAssertTrue(repo.git(["checkout", "-q", "main"]).isSuccess)
    try repo.write("a.txt", "main\n")
    XCTAssertTrue(repo.git(["commit", "-qam", "main"]).isSuccess)
    XCTAssertFalse(repo.git(["merge", "other"]).isSuccess)
    XCTAssertEqual(
      runStage(
        git,
        GitPartialStage(
          path: "a.txt", expectedIndex: .absent,
          expectedWorktree: .digest(try fileDigest("a.txt")), selection: .init(newLines: [0]))),
      .conflictsRemain)
  }

  @MainActor
  func testConcurrentExternalIndexModificationIsCaughtByCASWithoutCorruptingOtherFiles() throws {
    let fixture = try GitHangFixture()
    let clean = try fixture.installScript("clean.sh", body: fixture.waitingBody + "\ncat")
    defer { fixture.release() }
    let fRepo = try openRepo(cwd: fixture.root)
    try Data("*.slow filter=slow\n".utf8).write(
      to: URL(fileURLWithPath: fixture.root + "/.gitattributes"))
    try Data("a\nb\n".utf8).write(to: URL(fileURLWithPath: fixture.root + "/x.slow"))
    try Data("other\n".utf8).write(to: URL(fileURLWithPath: fixture.root + "/other.txt"))
    XCTAssertTrue(fixture.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(fixture.git(["commit", "-qm", "init"]).isSuccess)
    XCTAssertTrue(fixture.git(["config", "filter.slow.clean", clean]).isSuccess)

    let origOid = fixture.git(["rev-parse", ":x.slow"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let worktreeBytes = Data("A\nB\n".utf8)
    try worktreeBytes.write(to: URL(fileURLWithPath: fixture.root + "/x.slow"))

    var failure: GitWriteFailure?
    let done = expectation(description: "cas")
    fRepo.stagePartial(
      GitPartialStage(
        path: "x.slow", expectedIndex: .blob(oid: origOid),
        expectedWorktree: .digest(Data(SHA256.hash(data: worktreeBytes))),
        selection: .init(oldLines: [0], newLines: [0])),
      handle: .init(attended: true)
    ) {
      failure = $0
      done.fulfill()
    }
    XCTAssertTrue(fixture.pumpUntilHung(), "前提: hash-object の clean フィルタで止まっている")

    // 実行中に外部から対象ファイルの index と無関係な別ファイルの index を書き換える。
    let externalOid = GitRunner.shared.runSync(
      ["hash-object", "-w", "--stdin"], cwd: fixture.root, stdin: Data("EXTERNAL\n".utf8)
    ).stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
    XCTAssertTrue(
      fixture.git(["update-index", "--cacheinfo", "100644,\(externalOid),x.slow"]).isSuccess)
    try Data("other-staged\n".utf8).write(to: URL(fileURLWithPath: fixture.root + "/other.txt"))
    XCTAssertTrue(fixture.git(["add", "other.txt"]).isSuccess)

    fixture.release()
    wait(for: [done], timeout: 20)
    XCTAssertEqual(failure, .contentMismatch, "CAS 検知で .contentMismatch を返す")
    XCTAssertEqual(
      fixture.git(["rev-parse", ":x.slow"]).stdoutText.trimmingCharacters(
        in: .whitespacesAndNewlines),
      externalOid, "外部の index 書き換えを上書きしない")
    XCTAssertEqual(
      fixture.git(["cat-file", "blob", ":other.txt"]).stdoutText, "other-staged\n",
      "無関係な別ファイルのステージを失わない")
  }

  @MainActor
  func testConcurrentExternalWorktreeEditAbortsDiscardBeforeWriteAndIndexLockFailsCleanly() throws {
    let fixture = try GitHangFixture()
    let smudge = try fixture.installScript("smudge.sh", body: fixture.waitingBody + "\ncat")
    defer { fixture.release() }
    let fRepo = try openRepo(cwd: fixture.root)
    try Data("*.slow filter=slow\n".utf8).write(
      to: URL(fileURLWithPath: fixture.root + "/.gitattributes"))
    try Data("a\nb\n".utf8).write(to: URL(fileURLWithPath: fixture.root + "/x.slow"))
    XCTAssertTrue(fixture.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(fixture.git(["commit", "-qm", "init"]).isSuccess)
    XCTAssertTrue(fixture.git(["config", "filter.slow.smudge", smudge]).isSuccess)

    let origOid = fixture.git(["rev-parse", ":x.slow"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let worktreeBytes = Data("A\nB\n".utf8)
    try worktreeBytes.write(to: URL(fileURLWithPath: fixture.root + "/x.slow"))

    var failure: GitWriteFailure?
    let done = expectation(description: "discard-race")
    fRepo.discardPartial(
      GitPartialDiscard(
        path: "x.slow", expectedIndex: .blob(oid: origOid),
        expectedWorktree: .digest(Data(SHA256.hash(data: worktreeBytes))),
        selection: .init(oldLines: [0], newLines: [0])),
      handle: .init(attended: true)
    ) {
      failure = $0
      done.fulfill()
    }
    XCTAssertTrue(fixture.pumpUntilHung(), "前提: cat-file --filters で止まっている")
    try Data("EXTERNAL_WORKTREE\n".utf8).write(to: URL(fileURLWithPath: fixture.root + "/x.slow"))
    fixture.release()
    wait(for: [done], timeout: 20)
    XCTAssertEqual(failure, .contentMismatch)
    XCTAssertEqual(
      try String(contentsOfFile: fixture.root + "/x.slow", encoding: .utf8), "EXTERNAL_WORKTREE\n",
      "直前再照合で中止し外部変更を壊さない")

    // index.lock 競合時は .reason でエラーになり index を壊さない。
    let git = try repo.open()
    try repo.write("a.txt", "edited\n")
    let lockPath = repo.root + "/.git/index.lock"
    try Data().write(to: URL(fileURLWithPath: lockPath))
    defer { try? FileManager.default.removeItem(atPath: lockPath) }
    let locked = runStage(
      git,
      GitPartialStage(
        path: "a.txt", expectedIndex: .blob(oid: indexOid("a.txt")),
        expectedWorktree: .digest(try fileDigest("a.txt")),
        selection: .init(oldLines: [0], newLines: [0])))
    guard case .reason(let msg) = locked else {
      return XCTFail("index.lock は .reason を期待: \(String(describing: locked))")
    }
    XCTAssertTrue(msg.contains("index.lock"))
    XCTAssertEqual(indexText("a.txt"), "one\n")
  }

  func testUnsupportedForPartialHasLocalizedFailureText() {
    let failure = SourceControl.Failure(kind: .stage, cause: .git(.unsupportedForPartial))
    XCTAssertEqual(
      ScmFailureText.text(failure, .ja),
      "このファイルは行や変更箇所ごとの操作に対応していません。ファイル単位で操作してください。")
    XCTAssertEqual(
      ScmFailureText.text(failure, .en),
      "This file doesn't support partial staging or discarding. Use file-level actions instead.")
  }
  private func openRepo(cwd: String) throws -> GitRepo {
    var opened: GitRepo?
    let done = expectation(description: "GitRepo.open")
    GitRepo.open(cwd: cwd) {
      opened = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    return try XCTUnwrap(opened)
  }
}
