import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// コミット詳細読み取り（実 git）——通常・マージ・初回・空・rename・typechange 合算・浅いクローン境界・
/// 親欠落・存在しない OID・非 UTF-8 著者/題名の各経路を検証する。
final class GitRepoCommitDetailTests: OrbeTestCase {
  private var repo: TempGitRepo!

  override func setUpWithError() throws {
    repo = try TempGitRepo()
  }

  private func openRepo(at path: String? = nil) throws -> GitRepo {
    var opened: GitRepo?
    let done = expectation(description: "GitRepo.open")
    GitRepo.open(cwd: path ?? repo.dir.path) {
      opened = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    return try XCTUnwrap(opened)
  }

  private func detail(
    _ git: GitRepo, oid: String
  ) throws -> Result<GitCommitDetail, GitCommitDetailFailure> {
    var result: Result<GitCommitDetail, GitCommitDetailFailure>?
    let done = expectation(description: "commitDetail \(oid)")
    git.commitDetail(oid, handle: GitRunner.Handle()) {
      result = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    return try XCTUnwrap(result)
  }

  /// 通常コミット（追加・変更・削除・本文複数行・合計行数）と初回コミット（`--root`）を読める。
  func testRegularAndInitialCommitsReturnMetadataParentsAndFiles() throws {
    let git = try openRepo()
    let initialOid = repo.head()

    let initial = try detail(git, oid: initialOid).get()
    XCTAssertEqual(initial.oid, initialOid)
    XCTAssertEqual(initial.subject, "init")
    XCTAssertEqual(initial.body, "")
    XCTAssertEqual(initial.author, "t")
    XCTAssertNotNil(initial.authoredAt)
    XCTAssertEqual(initial.parents, [])
    XCTAssertFalse(initial.isMerge)
    XCTAssertEqual(
      initial.files,
      [
        GitCommitDetail.File(
          path: "a.txt", originalPath: nil, status: .added,
          counts: GitLineCounts(added: 1, deleted: 0), isBinary: false)
      ])
    XCTAssertEqual(initial.totalAdded, 1)
    XCTAssertEqual(initial.totalDeleted, 0)

    try repo.write("a.txt", "one\ntwo\nthree\n")
    try repo.write("b.txt", "alpha\nbeta\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "update files\n\nline 1\n\nline 2\n"]).isSuccess)
    let secondOid = repo.head()

    let second = try detail(git, oid: secondOid).get()
    XCTAssertEqual(second.subject, "update files")
    XCTAssertEqual(second.body, "line 1\n\nline 2")
    XCTAssertEqual(second.parents, [initialOid])
    XCTAssertEqual(second.firstParent, initialOid)
    XCTAssertFalse(second.isMerge)
    XCTAssertEqual(second.files.map(\.path), ["a.txt", "b.txt"])
    XCTAssertEqual(second.files[0].status, .modified)
    XCTAssertEqual(second.files[0].counts, GitLineCounts(added: 2, deleted: 0))
    XCTAssertEqual(second.files[1].status, .added)
    XCTAssertEqual(second.files[1].counts, GitLineCounts(added: 2, deleted: 0))
    XCTAssertEqual(second.totalAdded, 4)
    XCTAssertEqual(second.totalDeleted, 0)
  }

  /// マージコミットは親 2 件を保ち、1 つ目の親との差分と行数を返す。
  func testMergeCommitUsesFirstParentDiff() throws {
    let git = try openRepo()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    try repo.write("feat.txt", "f1\nf2\n")
    XCTAssertTrue(repo.git(["add", "feat.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "feat commit"]).isSuccess)
    let featOid = repo.head()

    XCTAssertTrue(repo.git(["switch", "-q", "main"]).isSuccess)
    try repo.write("main.txt", "m1\n")
    XCTAssertTrue(repo.git(["add", "main.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "main commit"]).isSuccess)
    let mainOid = repo.head()

    XCTAssertTrue(repo.git(["merge", "--no-ff", "-qm", "merge feat", "feat"]).isSuccess)
    let mergeOid = repo.head()

    let merged = try detail(git, oid: mergeOid).get()
    XCTAssertTrue(merged.isMerge)
    XCTAssertEqual(merged.parents, [mainOid, featOid])
    XCTAssertEqual(merged.firstParent, mainOid)
    XCTAssertEqual(merged.files.map(\.path), ["feat.txt"])
    XCTAssertEqual(merged.totalAdded, 2)
    XCTAssertEqual(merged.totalDeleted, 0)
  }

  /// 空コミット・rename・typechange と分割 numstat の合算を正しく読む。
  func testEmptyRenameAndTypechangeCommits() throws {
    let git = try openRepo()
    XCTAssertTrue(repo.git(["commit", "--allow-empty", "-qm", "empty commit"]).isSuccess)
    let emptyOid = repo.head()
    let empty = try detail(git, oid: emptyOid).get()
    XCTAssertEqual(empty.files, [])
    XCTAssertEqual(empty.totalAdded, 0)
    XCTAssertEqual(empty.totalDeleted, 0)

    try repo.write("long.txt", (1...10).map { "row \($0)\n" }.joined())
    XCTAssertTrue(repo.git(["add", "long.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "add long"]).isSuccess)
    XCTAssertTrue(repo.git(["mv", "long.txt", "moved.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "rename file"]).isSuccess)
    let renamed = try detail(git, oid: repo.head()).get()
    XCTAssertEqual(renamed.files.count, 1)
    XCTAssertEqual(renamed.files[0].path, "moved.txt")
    XCTAssertEqual(renamed.files[0].originalPath, "long.txt")
    XCTAssertEqual(renamed.files[0].status, .renamed)
    XCTAssertEqual(renamed.files[0].counts, GitLineCounts(added: 0, deleted: 0))

    // 通常ファイル → symlink の typechange。
    try FileManager.default.removeItem(at: repo.dir.appendingPathComponent("a.txt"))
    try FileManager.default.createSymbolicLink(
      atPath: repo.dir.appendingPathComponent("a.txt").path, withDestinationPath: "moved.txt")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "typechange"]).isSuccess)
    let typechanged = try detail(git, oid: repo.head()).get()
    XCTAssertEqual(typechanged.files.count, 1)
    XCTAssertEqual(typechanged.files[0].status, .typeChanged)
    XCTAssertEqual(typechanged.files[0].counts, GitLineCounts(added: 1, deleted: 1))

    // typechange で --numstat が 2 レコード（削除＋追加）へ割れた出力の合算と、copy（C）の originalPath 結合。
    let rawAndSplitNumstat = Data(
      (":100644 120000 1111111 2222222 T\0a.txt\0"
        + ":100644 100644 3333333 4444444 C095\0src.txt\0copy.txt\0"
        + "0\t3\ta.txt\0" + "2\t0\ta.txt\0"
        + "4\t1\t\0src.txt\0copy.txt\0").utf8)
    let parsed = try XCTUnwrap(GitRepo.parseCommitDiffTree(rawAndSplitNumstat))
    XCTAssertEqual(parsed.count, 2)
    XCTAssertEqual(parsed[0].counts, GitLineCounts(added: 2, deleted: 3))
    XCTAssertFalse(parsed[0].isBinary)
    XCTAssertEqual(parsed[1].status, .copied)
    XCTAssertEqual(parsed[1].path, "copy.txt")
    XCTAssertEqual(parsed[1].originalPath, "src.txt")
    XCTAssertEqual(parsed[1].counts, GitLineCounts(added: 4, deleted: 1))
  }

  /// 浅いクローン境界では `.shallowParentMissing`、非境界の親欠落では `.parentMissing`、
  /// 存在しない OID では `.commitMissing` を返す。unshallow 後は成功する。
  func testMissingCommitAndShallowParentFailureClassification() throws {
    let bare = repo.addOrigin()
    try repo.write("second.txt", "s1\ns2\n")
    XCTAssertTrue(repo.git(["add", "second.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "second"]).isSuccess)
    XCTAssertTrue(repo.git(["push", "-q", "origin", "main"]).isSuccess)
    let headOid = repo.head()

    let fullGit = try openRepo()
    let missingOid = String(repeating: "a", count: 40)
    XCTAssertEqual(try detail(fullGit, oid: missingOid), .failure(.commitMissing))

    let shallowDir = TestScratch.caseDir.appendingPathComponent(
      "shallow-detail-\(UUID().uuidString)")
    XCTAssertTrue(
      GitRunner.shared.runSync(
        ["clone", "-q", "--depth=1", "file://" + bare, shallowDir.path], cwd: repo.dir.path
      ).isSuccess)
    let shallowGit = try openRepo(at: shallowDir.path)
    XCTAssertEqual(try detail(shallowGit, oid: headOid), .failure(.shallowParentMissing))

    // shallow ファイルを退避すると非境界の親欠落（`.parentMissing`）として分類される。
    let shallowFile = (shallowGit.commonDir as NSString).appendingPathComponent("shallow")
    let savedShallow = try Data(contentsOf: URL(fileURLWithPath: shallowFile))
    try FileManager.default.removeItem(atPath: shallowFile)
    XCTAssertEqual(try detail(shallowGit, oid: headOid), .failure(.parentMissing))

    // 戻して unshallow すると詳細が読めるようになる。
    try savedShallow.write(to: URL(fileURLWithPath: shallowFile))
    XCTAssertTrue(
      GitRunner.shared.runSync(["fetch", "-q", "--unshallow"], cwd: shallowDir.path).isSuccess)
    let recovered = try detail(shallowGit, oid: headOid).get()
    XCTAssertEqual(recovered.files.map(\.path), ["second.txt"])
  }

  /// encoding ヘッダ無しの非 UTF-8 著者・題名・本文でも U+FFFD 置換で読める。
  func testNonUTF8CommitDetailDecodesLossily() throws {
    let tree = repo.git(["rev-parse", "HEAD^{tree}"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let parent = repo.head()
    var raw = Data("tree \(tree)\nparent \(parent)\nauthor ".utf8)
    raw.append(contentsOf: [0x6D, 0xFF, 0x6F])
    raw.append(Data(" <m@example.com> 1700000100 +0000\n".utf8))
    raw.append(Data("committer t <t@example.com> 1700000100 +0000\n\n".utf8))
    raw.append(Data("title ".utf8))
    raw.append(contentsOf: [0xFE])
    raw.append(Data("\n\nbody ".utf8))
    raw.append(contentsOf: [0xFF])
    raw.append(Data("\n".utf8))
    let hashed = GitRunner.shared.runSync(
      ["hash-object", "-t", "commit", "-w", "--stdin"], cwd: repo.dir.path, stdin: raw)
    XCTAssertTrue(hashed.isSuccess)
    let oid = hashed.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)

    let loaded = try detail(try openRepo(), oid: oid).get()
    XCTAssertEqual(loaded.author, "m\u{FFFD}o")
    XCTAssertEqual(loaded.subject, "title \u{FFFD}")
    XCTAssertEqual(loaded.body, "body \u{FFFD}")
    XCTAssertEqual(loaded.authoredAt, Date(timeIntervalSince1970: 1_700_000_100))
  }

  /// 削除・バイナリ・内容変更を伴う rename・スペースやタブや先頭 `:` を含むパスを 1 回の `diff-tree` で正しく読み、
  /// 非 UTF-8 パスが混在しても有効なファイルを落とさず返す。
  func testDeletionBinaryModifiedRenameSpecialPathsAndNonUTF8Paths() throws {
    let git = try openRepo()
    try repo.write("remove.txt", "d1\nd2\n")
    try repo.write("origin.txt", (1...10).map { "line \($0)\n" }.joined())
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "prepare edge files"]).isSuccess)

    XCTAssertTrue(repo.git(["rm", "-q", "remove.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["mv", "origin.txt", "renamed with space.txt"]).isSuccess)
    var editedLines = (1...10).map { "line \($0)\n" }
    editedLines[4] = "line 5 edited\n"
    editedLines.append("line 11\n")
    try repo.write("renamed with space.txt", editedLines.joined())
    try Data([0x00, 0x01, 0x02, 0xFF]).write(to: repo.url("image.bin"))
    let specialPaths = [
      "dir name/a\tb\"c.txt",
      ":colon-start.txt",
      "日本語 ファイル.txt",
    ]
    for path in specialPaths {
      try repo.write(path, "hello\nworld\n")
    }
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "edge cases"]).isSuccess)

    let loaded = try detail(git, oid: repo.head()).get()
    let byPath = Dictionary(uniqueKeysWithValues: loaded.files.map { ($0.path, $0) })

    XCTAssertEqual(byPath["remove.txt"]?.status, .deleted)
    XCTAssertEqual(byPath["remove.txt"]?.counts, GitLineCounts(added: 0, deleted: 2))
    XCTAssertEqual(byPath["remove.txt"]?.isBinary, false)

    XCTAssertEqual(byPath["image.bin"]?.status, .added)
    XCTAssertEqual(byPath["image.bin"]?.counts, GitLineCounts(added: 0, deleted: 0))
    XCTAssertEqual(byPath["image.bin"]?.isBinary, true)

    XCTAssertEqual(byPath["renamed with space.txt"]?.status, .renamed)
    XCTAssertEqual(byPath["renamed with space.txt"]?.originalPath, "origin.txt")
    XCTAssertEqual(byPath["renamed with space.txt"]?.counts, GitLineCounts(added: 2, deleted: 1))

    for path in specialPaths {
      XCTAssertEqual(byPath[path]?.status, .added, path)
      XCTAssertEqual(byPath[path]?.counts, GitLineCounts(added: 2, deleted: 0), path)
    }
    XCTAssertEqual(loaded.totalAdded, 8, "バイナリは 0 としてテキスト分だけ合算する")
    XCTAssertEqual(loaded.totalDeleted, 3)

    // 非 UTF-8 パスが混在しても全体を失敗させず、有効な UTF-8 ファイルだけを残す。
    var mixed = Data(":000000 100644 0000000 1111111 A\0".utf8)
    mixed.append(contentsOf: [0x62, 0xFF, 0x61, 0x64, 0x00])
    mixed.append(Data(":000000 100644 0000000 2222222 A\0ok.txt\0".utf8))
    mixed.append(Data("1\t0\t".utf8))
    mixed.append(contentsOf: [0x62, 0xFF, 0x61, 0x64, 0x00])
    mixed.append(Data("3\t0\tok.txt\0".utf8))
    let parsed = try XCTUnwrap(GitRepo.parseCommitDiffTree(mixed))
    XCTAssertEqual(parsed.map(\.path), ["ok.txt"])
    XCTAssertEqual(parsed[0].counts, GitLineCounts(added: 3, deleted: 0))
  }

  /// コミット本文に `parent <sha>` 行が含まれていても、ヘッダの親と誤認せず初回コミットや単一親として扱う。
  func testCommitBodyContainingParentHeaderLineIsNotMisreadAsParent() throws {
    let fakeParent = String(repeating: "f", count: 40)
    let fresh = try TempGitRepo(initialCommit: false)
    try fresh.write("first.txt", "root\n")
    XCTAssertTrue(fresh.git(["add", "first.txt"]).isSuccess)
    XCTAssertTrue(
      fresh.git(["commit", "-qm", "root commit\n\nparent \(fakeParent)\n"]).isSuccess)
    let freshGit = try openRepo(at: fresh.dir.path)

    let rootDetail = try detail(freshGit, oid: fresh.head()).get()
    XCTAssertEqual(rootDetail.parents, [])
    XCTAssertFalse(rootDetail.isMerge)
    XCTAssertEqual(rootDetail.files.map(\.path), ["first.txt"])

    try fresh.write("second.txt", "next\n")
    XCTAssertTrue(fresh.git(["add", "second.txt"]).isSuccess)
    XCTAssertTrue(
      fresh.git(["commit", "-qm", "second\n\nparent \(fakeParent)\nparent \(fakeParent)\n"])
        .isSuccess)
    let childDetail = try detail(freshGit, oid: fresh.head()).get()
    XCTAssertEqual(childDetail.parents.count, 1)
    XCTAssertFalse(childDetail.isMerge)
  }
}

extension GitRepoCommitDetailTests {
  /// CRLF（`\r\n`）末尾のコミット本文から末尾改行が正しく除去され、CRLF のみの本文は空文字列になる。
  func testCommitBodyStripsTrailingCRLF() throws {
    let git = try openRepo()
    let tree = repo.git(["rev-parse", "HEAD^{tree}"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let parent = repo.head()

    func hashCommit(message: String) -> String {
      let header =
        "tree \(tree)\nparent \(parent)\n"
        + "author t <t@example.com> 1700000200 +0000\n"
        + "committer t <t@example.com> 1700000200 +0000\n\n"
      let raw = Data((header + message).utf8)
      let hashed = GitRunner.shared.runSync(
        ["hash-object", "-t", "commit", "-w", "--stdin"], cwd: repo.dir.path, stdin: raw)
      XCTAssertTrue(hashed.isSuccess)
      return hashed.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    let crlfOid = hashCommit(message: "crlf subject\r\n\r\nline 1\r\nline 2\r\n\r\n")
    let crlfDetail = try detail(git, oid: crlfOid).get()
    XCTAssertEqual(crlfDetail.subject, "crlf subject")
    XCTAssertEqual(crlfDetail.body, "line 1\r\nline 2")

    let emptyBodyOid = hashCommit(message: "only crlf body\r\n\r\n\r\n\r\n")
    let emptyBodyDetail = try detail(git, oid: emptyBodyOid).get()
    XCTAssertEqual(emptyBodyDetail.body, "")
  }

  /// `GitRunner.Handle.cancel()` 済みのハンドルでは後続段を起動せず完了クロージャも呼ばれない。
  func testCancelledHandleSkipsExecutionAndDoesNotComplete() throws {
    let git = try openRepo()
    let oid = repo.head()

    // 対: キャンセルしていないハンドルでは同じ OID の詳細が返る。
    let normalHandle = GitRunner.Handle()
    var normalCompleted = false
    let normalDone = expectation(description: "normal commitDetail")
    git.commitDetail(oid, handle: normalHandle) { _ in
      normalCompleted = true
      normalDone.fulfill()
    }
    wait(for: [normalDone], timeout: 20)
    XCTAssertTrue(normalCompleted)

    // キャンセル済みハンドルでは完了クロージャが呼ばれない。
    let cancelled = GitRunner.Handle()
    cancelled.cancel()
    var cancelledCompleted = false
    git.commitDetail(oid, handle: cancelled) { _ in
      cancelledCompleted = true
    }

    // 実行直後にキャンセルしても後続段へ進まず完了しない。
    let inFlight = GitRunner.Handle()
    var inFlightCompleted = false
    git.commitDetail(oid, handle: inFlight) { _ in
      inFlightCompleted = true
    }
    inFlight.cancel()

    // 同キュー上の後続 commitDetail が完了するまで待ってから未完了を確認する。
    let probeDone = expectation(description: "probe commitDetail")
    git.commitDetail(oid, handle: GitRunner.Handle()) { _ in probeDone.fulfill() }
    wait(for: [probeDone], timeout: 20)
    XCTAssertFalse(cancelledCompleted)
    XCTAssertFalse(inFlightCompleted)
  }
}
