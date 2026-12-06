import CryptoKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `GitRepo` 部分操作の並行競合・原子的 CAS・`index.lock`・一時ファイル非残留、および既知不具合の再現テスト。
extension GitRepoPartialTests {
  @MainActor
  func testConcurrentExternalIndexModificationIsCaughtByCASOnStageAndUnstage() throws {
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
    let done = expectation(description: "cas-stage")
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

    // 実行中に外部から対象ファイルと別ファイルの index を書き換える。
    let externalOid = GitRunner.shared.runSync(
      ["hash-object", "-w", "--stdin"], cwd: fixture.root, stdin: Data("EXTERNAL\n".utf8)
    ).stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
    XCTAssertTrue(
      fixture.git(["update-index", "--cacheinfo", "100644,\(externalOid),x.slow"]).isSuccess)
    try Data("other-staged\n".utf8).write(to: URL(fileURLWithPath: fixture.root + "/other.txt"))
    XCTAssertTrue(fixture.git(["add", "other.txt"]).isSuccess)

    fixture.release()
    wait(for: [done], timeout: 20)
    XCTAssertEqual(failure, .contentMismatch)
    XCTAssertEqual(
      fixture.git(["rev-parse", ":x.slow"]).stdoutText.trimmingCharacters(
        in: .whitespacesAndNewlines),
      externalOid, "外部の index 書き換えを上書きしない")
    XCTAssertEqual(
      fixture.git(["cat-file", "blob", ":other.txt"]).stdoutText, "other-staged\n",
      "無関係な別ファイルのステージを失わない")
  }

  @MainActor
  func testConcurrentExternalIndexModificationIsCaughtByCASOnUnstage() throws {
    let fixture = try GitHangFixture()
    let clean = try fixture.installScript("clean-unstage.sh", body: fixture.waitingBody + "\ncat")
    defer { fixture.release() }
    let fRepo = try openRepo(cwd: fixture.root)
    try Data("*.slow filter=slow\n".utf8).write(
      to: URL(fileURLWithPath: fixture.root + "/.gitattributes"))
    try Data("a\nb\n".utf8).write(to: URL(fileURLWithPath: fixture.root + "/x.slow"))
    try Data("other\n".utf8).write(to: URL(fileURLWithPath: fixture.root + "/other.txt"))
    XCTAssertTrue(fixture.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(fixture.git(["commit", "-qm", "init"]).isSuccess)
    let headOid = fixture.git(["rev-parse", "HEAD:x.slow"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)
    try Data("A\nB\n".utf8).write(to: URL(fileURLWithPath: fixture.root + "/x.slow"))
    XCTAssertTrue(fixture.git(["add", "x.slow"]).isSuccess)
    let stagedOid = fixture.git(["rev-parse", ":x.slow"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)
    XCTAssertTrue(fixture.git(["config", "filter.slow.clean", clean]).isSuccess)

    var failure: GitWriteFailure?
    let done = expectation(description: "cas-unstage")
    fRepo.unstagePartial(
      GitPartialUnstage(
        path: "x.slow", originalPath: nil, expectedHead: .blob(oid: headOid),
        expectedIndex: .blob(oid: stagedOid), selection: .init(oldLines: [0], newLines: [0])),
      handle: .init(attended: true)
    ) {
      failure = $0
      done.fulfill()
    }
    XCTAssertTrue(fixture.pumpUntilHung(), "前提: unstage の clean フィルタで止まっている")

    let externalOid = GitRunner.shared.runSync(
      ["hash-object", "-w", "--stdin"], cwd: fixture.root, stdin: Data("EXT_UNSTAGE\n".utf8)
    ).stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
    XCTAssertTrue(
      fixture.git(["update-index", "--cacheinfo", "100644,\(externalOid),x.slow"]).isSuccess)
    try Data("other-unstaged-keep\n".utf8).write(
      to: URL(fileURLWithPath: fixture.root + "/other.txt"))
    XCTAssertTrue(fixture.git(["add", "other.txt"]).isSuccess)

    fixture.release()
    wait(for: [done], timeout: 20)
    XCTAssertEqual(failure, .contentMismatch)
    XCTAssertEqual(
      fixture.git(["rev-parse", ":x.slow"]).stdoutText.trimmingCharacters(
        in: .whitespacesAndNewlines),
      externalOid)
    XCTAssertEqual(
      fixture.git(["cat-file", "blob", ":other.txt"]).stdoutText, "other-unstaged-keep\n")
  }

  @MainActor
  func testConcurrentExternalWorktreeOrIndexEditAbortsDiscardAndIndexLockFailsCleanly() throws {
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
    let req = GitPartialDiscard(
      path: "x.slow", expectedIndex: .blob(oid: origOid),
      expectedWorktree: .digest(Data(SHA256.hash(data: worktreeBytes))),
      selection: .init(oldLines: [0], newLines: [0]))

    // 1. smudge 中に作業ツリーが書き換わったら直前再照合で中止し外部変更と一時ファイル非残留を保つ。
    var failure1: GitWriteFailure?
    let done1 = expectation(description: "discard-worktree-race")
    fRepo.discardPartial(req, handle: .init(attended: true)) {
      failure1 = $0
      done1.fulfill()
    }
    XCTAssertTrue(fixture.pumpUntilHung())
    try Data("EXTERNAL_WORKTREE\n".utf8).write(to: URL(fileURLWithPath: fixture.root + "/x.slow"))
    fixture.release()
    wait(for: [done1], timeout: 20)
    XCTAssertEqual(failure1, .contentMismatch)
    XCTAssertEqual(
      try String(contentsOfFile: fixture.root + "/x.slow", encoding: .utf8), "EXTERNAL_WORKTREE\n")
    try assertNoPartialTempFiles(in: fixture.root)

    // 2. index.lock 競合時は .reason で失敗し index を壊さない。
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

  @MainActor
  func testConcurrentExternalIndexEditDuringDiscardSmudgeAbortsBeforeWrite() throws {
    let fixture = try GitHangFixture()
    let smudge = try fixture.installScript("smudge-idx.sh", body: fixture.waitingBody + "\ncat")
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
    let done = expectation(description: "discard-index-race")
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
    XCTAssertTrue(fixture.pumpUntilHung())
    let externalOid = GitRunner.shared.runSync(
      ["hash-object", "-w", "--stdin"], cwd: fixture.root, stdin: Data("NEW_INDEX\n".utf8)
    ).stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
    XCTAssertTrue(
      fixture.git(["update-index", "--cacheinfo", "100644,\(externalOid),x.slow"]).isSuccess)
    fixture.release()
    wait(for: [done], timeout: 20)
    XCTAssertEqual(failure, .contentMismatch)
    XCTAssertEqual(
      try Data(contentsOf: URL(fileURLWithPath: fixture.root + "/x.slow")), worktreeBytes)
    try assertNoPartialTempFiles(in: fixture.root)
  }

  // MARK: - 既知不具合の再現（XCTExpectFailure）

  /// バグ疑い 1: `ls-files -s -z -- :(literal)<dir>` が配下ファイルを返すため、ディレクトリパスや
  /// ファイル→ディレクトリ置換（`D  foo` + `A  foo/bar.txt`）で配下エントリを誤一致させず `.unsupportedForPartial` を返すべき。
  func testDirectoryPathAndFileReplacedByDirectoryAreNotMatchedAsDescendantIndexEntry() throws {
    try repo.write("dir/child.txt", "c\n")
    try repo.write("foo", "head-file\n")
    XCTAssertTrue(repo.git(["add", "dir/child.txt", "foo"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "df"]).isSuccess)
    XCTAssertTrue(repo.git(["rm", "-q", "foo"]).isSuccess)
    try repo.write("foo/bar.txt", "bar\n")
    XCTAssertTrue(repo.git(["add", "foo/bar.txt"]).isSuccess)

    let git = try repo.open()
    XCTExpectFailure("バグ疑い 1: parseSingleIndexRecord が ls-files の配下エントリを誤一致する") {
      XCTAssertEqual(
        runStage(
          git,
          GitPartialStage(
            path: "dir", expectedIndex: .absent, expectedWorktree: .absent,
            selection: .init(newLines: [0]))),
        .unsupportedForPartial)
      XCTAssertEqual(
        runDiscard(
          git,
          GitPartialDiscard(
            path: "foo", expectedIndex: .absent, expectedWorktree: .absent,
            selection: .init(oldLines: [0]))),
        .unsupportedForPartial)
    }
  }

  /// バグ疑い 2: `HEAD` にディレクトリ `swap/` があり index で通常ファイル `swap` へ置き換えた（`A  swap`）場合、
  /// `HEAD` の `tree` エントリは `.absent` として扱い、部分解除が成功すべき。
  func testUnstagePartialSucceedsWhenHeadHadDirectoryReplacedByFile() throws {
    try repo.write("swap/child.txt", "c\n")
    XCTAssertTrue(repo.git(["add", "swap/child.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "dir"]).isSuccess)
    XCTAssertTrue(repo.git(["rm", "-rq", "swap"]).isSuccess)
    try repo.write("swap", "one\ntwo\n")
    XCTAssertTrue(repo.git(["add", "swap"]).isSuccess)

    let git = try repo.open()
    XCTExpectFailure("バグ疑い 2: parseHeadTreeRecord が HEAD の tree エントリを .unsupportedForPartial にする") {
      XCTAssertNil(
        runUnstage(
          git,
          GitPartialUnstage(
            path: "swap", originalPath: nil, expectedHead: .absent,
            expectedIndex: .blob(oid: indexOid("swap")), selection: .init(newLines: [1]))))
      XCTAssertEqual(indexText("swap"), "one\n")
    }
  }
}
