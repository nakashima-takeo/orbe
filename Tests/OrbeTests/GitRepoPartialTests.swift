import CryptoKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `GitRepo` のハンク・行単位の部分操作（実 git 結合テスト）——ステージ・解除・破棄の基本動作、CRLF と
/// `has_crlf_in_index`、非 1:1 clean/smudge フィルタ、rename、未追跡・`git add -N`、削除ファイル。
final class GitRepoPartialTests: OrbeTestCase {
  var repo: TempGitRepo!

  override func setUpWithError() throws {
    repo = try TempGitRepo()
  }

  // MARK: - ヘルパ

  func indexOid(_ path: String) -> String {
    repo.git(["rev-parse", ":" + path]).stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  func headOid(_ path: String) -> String {
    repo.git(["rev-parse", "HEAD:" + path]).stdoutText.trimmingCharacters(
      in: .whitespacesAndNewlines)
  }

  func fileDigest(_ path: String) throws -> Data {
    Data(SHA256.hash(data: try Data(contentsOf: repo.url(path))))
  }

  func indexText(_ path: String) -> String {
    let oid = indexOid(path)
    return repo.git(["cat-file", "--filters", "--path=" + path, oid]).stdoutText
  }

  func indexRawBytes(_ path: String) -> Data {
    repo.git(["cat-file", "blob", indexOid(path)]).stdout
  }

  func runStage(
    _ git: GitRepo, _ request: GitPartialStage, handle: GitRunner.Handle = .init(attended: true)
  ) -> GitWriteFailure? {
    var result: GitWriteFailure?
    let done = expectation(description: "stagePartial")
    git.stagePartial(request, handle: handle) {
      result = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    return result
  }

  func runUnstage(
    _ git: GitRepo, _ request: GitPartialUnstage, handle: GitRunner.Handle = .init(attended: true)
  ) -> GitWriteFailure? {
    var result: GitWriteFailure?
    let done = expectation(description: "unstagePartial")
    git.unstagePartial(request, handle: handle) {
      result = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    return result
  }

  func runDiscard(
    _ git: GitRepo, _ request: GitPartialDiscard, handle: GitRunner.Handle = .init(attended: true)
  ) -> GitWriteFailure? {
    var result: GitWriteFailure?
    let done = expectation(description: "discardPartial")
    git.discardPartial(request, handle: handle) {
      result = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    return result
  }

  // MARK: - 基本のハンク・行単位ステージ・解除・破棄

  func testStageUnstageAndDiscardByHunkAndLinesWithUnchangedExclusionAndPermissions() throws {
    let base = "1\n2\n3\n4\n5\n6\n"
    try repo.write("f.txt", base)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: repo.root + "/f.txt")
    XCTAssertTrue(repo.git(["add", "f.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "base"]).isSuccess)

    let edited = "1\nTWO\n3\n4\nFIVE\n6\n"
    try repo.write("f.txt", edited)
    let git = try repo.open()
    let hunks = LineDiff.hunks(old: base, new: edited, limit: .edits(10_000))
    XCTAssertEqual(hunks.count, 2)

    // 未変更行（row 0, row 2）が混じっていても 1 つ目のハンクだけが index に入る。
    let withContext = LinePatch.Selection(oldLines: [0, 1, 2], newLines: [0, 1, 2])
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: "f.txt", expectedIndex: .blob(oid: indexOid("f.txt")),
          expectedWorktree: .digest(try fileDigest("f.txt")), selection: withContext)))
    XCTAssertEqual(indexText("f.txt"), "1\nTWO\n3\n4\n5\n6\n")
    XCTAssertTrue(repo.git(["diff", "--cached", "--", "f.txt"]).stdoutText.contains("+TWO"))
    XCTAssertFalse(repo.git(["diff", "--cached", "--", "f.txt"]).stdoutText.contains("+FIVE"))
    XCTAssertTrue(repo.git(["diff", "--", "f.txt"]).stdoutText.contains("+FIVE"))

    // 2 つ目のハンクを破棄すると 1 つ目のステージ済み内容に一致し、実行権限 0755 を保つ。
    let hunksAfter = LineDiff.hunks(
      old: indexText("f.txt"), new: edited, limit: .edits(10_000))
    XCTAssertEqual(hunksAfter.count, 1)
    XCTAssertNil(
      runDiscard(
        git,
        GitPartialDiscard(
          path: "f.txt", expectedIndex: .blob(oid: indexOid("f.txt")),
          expectedWorktree: .digest(try fileDigest("f.txt")), selection: .hunk(hunksAfter[0]))))
    XCTAssertEqual(
      try String(contentsOf: repo.url("f.txt"), encoding: .utf8), "1\nTWO\n3\n4\n5\n6\n")
    let attrs = try FileManager.default.attributesOfItem(atPath: repo.root + "/f.txt")
    XCTAssertEqual(attrs[.posixPermissions] as? Int, 0o755, "破棄後も元の実行権限を保つ")
    XCTAssertTrue(repo.git(["diff", "--", "f.txt"]).stdoutText.isEmpty)

    // 1 つ目のハンクを解除すると index が HEAD へ戻る。
    XCTAssertNil(
      runUnstage(
        git,
        GitPartialUnstage(
          path: "f.txt", originalPath: nil, expectedHead: .blob(oid: headOid("f.txt")),
          expectedIndex: .blob(oid: indexOid("f.txt")), selection: .hunk(hunks[0]))))
    XCTAssertEqual(indexText("f.txt"), base)
    XCTAssertTrue(repo.git(["diff", "--cached", "--", "f.txt"]).stdoutText.isEmpty)
  }

  // MARK: - CRLF と has_crlf_in_index

  func testCRLFWithAttributesAutocrlfAndLegacyCRLFInIndex() throws {
    try repo.write(".gitattributes", "*.crlf text eol=crlf\n")
    try repo.write("a.crlf", "one\r\ntwo\r\nthree\r\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "crlf"]).isSuccess)

    try repo.write("a.crlf", "ONE\r\ntwo\r\nTHREE\r\n")
    let git = try repo.open()
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: "a.crlf", expectedIndex: .blob(oid: indexOid("a.crlf")),
          expectedWorktree: .digest(try fileDigest("a.crlf")),
          selection: .init(oldLines: [0], newLines: [0]))))
    // index 生 blob は LF 正規化され、checkout（--filters）で CRLF へ往復する。
    XCTAssertEqual(indexRawBytes("a.crlf"), Data("ONE\ntwo\nthree\n".utf8))
    XCTAssertEqual(indexText("a.crlf"), "ONE\r\ntwo\r\nthree\r\n")

    // has_crlf_in_index: 生 CRLF を index に持つファイルに後から `* text=auto eol=crlf` を付けても全行 LF 化しない。
    XCTAssertTrue(repo.git(["config", "core.autocrlf", "false"]).isSuccess)
    try repo.write("legacy.dat", "alpha\r\nbeta\r\ngamma\r\n")
    XCTAssertTrue(repo.git(["add", "legacy.dat"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "legacy"]).isSuccess)
    XCTAssertEqual(indexRawBytes("legacy.dat"), Data("alpha\r\nbeta\r\ngamma\r\n".utf8))

    try repo.write(".gitattributes", "*.crlf text eol=crlf\n*.dat text=auto eol=crlf\n")
    try repo.write("legacy.dat", "ALPHA\r\nbeta\r\nGAMMA\r\n")
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: "legacy.dat", expectedIndex: .blob(oid: indexOid("legacy.dat")),
          expectedWorktree: .digest(try fileDigest("legacy.dat")),
          selection: .init(oldLines: [0], newLines: [0]))))
    XCTAssertEqual(
      indexRawBytes("legacy.dat"), Data("ALPHA\r\nbeta\r\ngamma\r\n".utf8),
      "既存 index の生 CRLF を保ち、無関係な全行差分を生まない")

    // core.autocrlf=true（属性なし新規 CRLF ファイル）でも index 格納が LF 正規化され checkout 往復する。
    XCTAssertTrue(repo.git(["config", "core.autocrlf", "true"]).isSuccess)
    try repo.write("auto.log", "x\r\ny\r\n")
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: "auto.log", expectedIndex: .absent,
          expectedWorktree: .digest(try fileDigest("auto.log")),
          selection: .init(newLines: [0]))))
    XCTAssertEqual(indexRawBytes("auto.log"), Data("x\n".utf8))
    XCTAssertEqual(indexText("auto.log"), "x\r\n")
  }

  // MARK: - 非 1:1 clean / smudge フィルタ

  func testNonOneToOneCleanAndSmudgeFilterRoundTripsCleanly() throws {
    let dir = TestScratch.caseDir.appendingPathComponent("filters-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let clean = dir.appendingPathComponent("clean.py").path
    let smudge = dir.appendingPathComponent("smudge.py").path
    try """
    #!/usr/bin/env python3
    import base64, sys
    raw = sys.stdin.buffer.read()
    sys.stdout.buffer.write(b"B64:" + base64.b64encode(raw) + b"\\n")
    """.write(toFile: clean, atomically: true, encoding: .utf8)
    try """
    #!/usr/bin/env python3
    import base64, sys
    data = sys.stdin.buffer.read().strip()
    assert data.startswith(b"B64:")
    sys.stdout.buffer.write(base64.b64decode(data[4:]))
    """.write(toFile: smudge, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: clean)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: smudge)

    XCTAssertTrue(repo.git(["config", "filter.pack.clean", clean]).isSuccess)
    XCTAssertTrue(repo.git(["config", "filter.pack.smudge", smudge]).isSuccess)
    XCTAssertTrue(repo.git(["config", "filter.pack.required", "true"]).isSuccess)
    try repo.write(".gitattributes", "*.pack filter=pack\n")
    try repo.write("data.pack", "line1\nline2\nline3\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "pack"]).isSuccess)

    try repo.write("data.pack", "LINE1\nline2\nLINE3\n")
    let git = try repo.open()
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: "data.pack", expectedIndex: .blob(oid: indexOid("data.pack")),
          expectedWorktree: .digest(try fileDigest("data.pack")),
          selection: .init(oldLines: [0], newLines: [0]))))
    XCTAssertTrue(indexRawBytes("data.pack").starts(with: Data("B64:".utf8)))
    XCTAssertEqual(indexText("data.pack"), "LINE1\nline2\nline3\n")

    // checkout で作業ツリーへ展開した姿が一致する。
    XCTAssertTrue(repo.git(["checkout", "--", "data.pack"]).isSuccess)
    XCTAssertEqual(
      try String(contentsOf: repo.url("data.pack"), encoding: .utf8), "LINE1\nline2\nline3\n")

    // 部分解除も非 1:1 フィルタを通して HEAD へ戻る。
    XCTAssertNil(
      runUnstage(
        git,
        GitPartialUnstage(
          path: "data.pack", originalPath: nil, expectedHead: .blob(oid: headOid("data.pack")),
          expectedIndex: .blob(oid: indexOid("data.pack")),
          selection: .init(oldLines: [0], newLines: [0]))))
    XCTAssertEqual(indexText("data.pack"), "line1\nline2\nline3\n")
  }

  // MARK: - rename（R. / RM）

  func testRenamePartialStageAndUnstageAllContentKeepsPureRenameStaged() throws {
    let body = (1...8).map { "line \($0)\n" }.joined()
    try repo.write("old.txt", body)
    XCTAssertTrue(repo.git(["add", "old.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "old"]).isSuccess)
    XCTAssertTrue(repo.git(["mv", "old.txt", "moved.txt"]).isSuccess)
    let stagedEdited = body.replacingOccurrences(of: "line 2", with: "LINE 2")
    try repo.write("moved.txt", stagedEdited)
    XCTAssertTrue(repo.git(["add", "moved.txt"]).isSuccess)
    let worktreeEdited = stagedEdited.replacingOccurrences(of: "line 7", with: "LINE 7")
    try repo.write("moved.txt", worktreeEdited)

    let git = try repo.open()
    // RM 状態で作業ツリーのハンクを部分ステージ。
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: "moved.txt", expectedIndex: .blob(oid: indexOid("moved.txt")),
          expectedWorktree: .digest(try fileDigest("moved.txt")),
          selection: .init(oldLines: [6], newLines: [6]))))
    XCTAssertEqual(indexText("moved.txt"), worktreeEdited)

    // 全内容ハンクを部分解除するとリネーム自体は純粋な R. としてステージ済みに残る。
    let hunks = LineDiff.hunks(old: body, new: worktreeEdited, limit: .edits(10_000))
    let allOld = Set(hunks.flatMap(\.oldLines))
    let allNew = Set(hunks.flatMap(\.newLines))
    XCTAssertNil(
      runUnstage(
        git,
        GitPartialUnstage(
          path: "moved.txt", originalPath: "old.txt", expectedHead: .blob(oid: headOid("old.txt")),
          expectedIndex: .blob(oid: indexOid("moved.txt")),
          selection: .init(oldLines: allOld, newLines: allNew))))
    XCTAssertEqual(indexText("moved.txt"), body)
    let statusOut = repo.git(["status", "--porcelain"]).stdoutText
    XCTAssertTrue(
      statusOut.contains("R  old.txt -> moved.txt") || statusOut.contains("RM old.txt -> moved.txt")
    )
  }
}
