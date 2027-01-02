import CryptoKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

final class GitRepoPartialTests: OrbeTestCase {
  var repo: TempGitRepo!

  override func setUpWithError() throws {
    repo = try TempGitRepo()
  }

  func indexOid(_ path: String) -> String {
    let out = repo.git(["ls-files", "-s", "-z", "--", ":(literal)" + path]).stdout
    guard let first = out.split(separator: 0).first,
      let line = String(bytes: first, encoding: .utf8),
      let tab = line.firstIndex(of: "\t")
    else { return "" }
    let fields = line[..<tab].split(separator: " ")
    return fields.count == 3 ? String(fields[1]) : ""
  }

  func headOid(_ path: String) -> String {
    repo.git(["rev-parse", "HEAD:" + path]).stdoutText.trimmingCharacters(
      in: .whitespacesAndNewlines)
  }

  func fileDigest(_ path: String) throws -> Data {
    Data(SHA256.hash(data: try Data(contentsOf: repo.url(path))))
  }

  func indexText(_ path: String, file: StaticString = #filePath, line: UInt = #line) -> String {
    let oid = indexOid(path)
    XCTAssertFalse(oid.isEmpty, "index に \(path) の blob が存在する", file: file, line: line)
    let out = repo.git(["cat-file", "--filters", "--path=" + path, oid])
    XCTAssertTrue(
      out.isSuccess, "cat-file --filters が成功する: \(out.stderrText)", file: file, line: line)
    return out.stdoutText
  }

  func indexRawBytes(_ path: String, file: StaticString = #filePath, line: UInt = #line) -> Data {
    let oid = indexOid(path)
    XCTAssertFalse(oid.isEmpty, "index に \(path) の blob が存在する", file: file, line: line)
    let out = repo.git(["cat-file", "blob", oid])
    XCTAssertTrue(out.isSuccess, "cat-file blob が成功する: \(out.stderrText)", file: file, line: line)
    return out.stdout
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

  func openRepo(cwd: String) throws -> GitRepo {
    var opened: GitRepo?
    let done = expectation(description: "GitRepo.open")
    GitRepo.open(cwd: cwd) {
      opened = $0.repo
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    return try XCTUnwrap(opened)
  }

  func assertNoPartialTempFiles(
    in directoryPath: String, file: StaticString = #filePath, line: UInt = #line
  )
    throws
  {
    let items = try FileManager.default.contentsOfDirectory(atPath: directoryPath)
    let leftovers = items.filter { $0.hasPrefix(".orbe-partial-") }
    XCTAssertEqual(leftovers, [], "一時ファイルが残留しない", file: file, line: line)
  }

  func testStageUnstageAndDiscardByHunkAndSubHunkLinesWithUnchangedExclusionAndPermissions() throws
  {
    let base = "1\n2\n3\n4\n5\n6\n"
    try repo.write("f.txt", base)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: repo.root + "/f.txt")
    XCTAssertTrue(repo.git(["add", "f.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "base"]).isSuccess)
    let edited = "1\nTWO\nTHREE\n4\nFIVE\n6\n"
    try repo.write("f.txt", edited)
    let git = try repo.open()
    let initialOid = indexOid("f.txt")

    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: "f.txt", expectedIndex: .blob(oid: initialOid),
          expectedWorktree: .digest(try fileDigest("f.txt")),
          selection: .init(oldLines: [0, 3], newLines: [0, 3]))))
    XCTAssertEqual(indexOid("f.txt"), initialOid)

    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: "f.txt", expectedIndex: .blob(oid: initialOid),
          expectedWorktree: .digest(try fileDigest("f.txt")),
          selection: .init(oldLines: [0, 1, 3], newLines: [0, 1, 3]))))
    XCTAssertEqual(indexText("f.txt"), "1\n3\nTWO\n4\n5\n6\n")
    let cached = repo.git(["diff", "--cached", "--", "f.txt"]).stdoutText
    XCTAssertTrue(cached.contains("+TWO") && !cached.contains("+THREE"))
    XCTAssertTrue(repo.git(["diff", "--", "f.txt"]).stdoutText.contains("+FIVE"))

    let hunksAfter = LineDiff.hunks(old: indexText("f.txt"), new: edited, limit: LineDiff.diff)
    XCTAssertEqual(hunksAfter.count, 3)
    XCTAssertNil(
      runDiscard(
        git,
        GitPartialDiscard(
          path: "f.txt", expectedIndex: .blob(oid: indexOid("f.txt")),
          expectedWorktree: .digest(try fileDigest("f.txt")), selection: .hunk(hunksAfter[2]))))
    XCTAssertEqual(
      try String(contentsOf: repo.url("f.txt"), encoding: .utf8), "1\nTWO\nTHREE\n4\n5\n6\n")
    let attrs = try FileManager.default.attributesOfItem(atPath: repo.root + "/f.txt")
    XCTAssertEqual(attrs[.posixPermissions] as? Int, 0o755)
    try assertNoPartialTempFiles(in: repo.root)

    XCTAssertTrue(repo.git(["checkout", "--", "f.txt"]).isSuccess)
    XCTAssertEqual(
      try String(contentsOf: repo.url("f.txt"), encoding: .utf8), "1\n3\nTWO\n4\n5\n6\n")
    let stagedHunks = LineDiff.hunks(old: base, new: indexText("f.txt"), limit: LineDiff.diff)
    let allStaged = LinePatch.Selection(
      oldLines: Set(stagedHunks.flatMap(\.oldLines)),
      newLines: Set(stagedHunks.flatMap(\.newLines)))
    XCTAssertNil(
      runUnstage(
        git,
        GitPartialUnstage(
          path: "f.txt", originalPath: nil, expectedHead: .blob(oid: headOid("f.txt")),
          expectedIndex: .blob(oid: indexOid("f.txt")), selection: allStaged)))
    XCTAssertEqual(indexText("f.txt"), base)
    XCTAssertTrue(repo.git(["diff", "--cached", "--", "f.txt"]).stdoutText.isEmpty)
  }

  private func installBase64Filter() throws {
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
  }

  func testNonOneToOneCleanAndSmudgeFilterRoundTripsCleanly() throws {
    try installBase64Filter()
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

    try repo.write("data.pack", "EDIT1\nline2\nLINE3\n")
    XCTAssertNil(
      runDiscard(
        git,
        GitPartialDiscard(
          path: "data.pack", expectedIndex: .blob(oid: indexOid("data.pack")),
          expectedWorktree: .digest(try fileDigest("data.pack")),
          selection: .init(oldLines: [2], newLines: [2]))))
    XCTAssertEqual(
      try String(contentsOf: repo.url("data.pack"), encoding: .utf8), "EDIT1\nline2\nline3\n")

    XCTAssertTrue(repo.git(["checkout", "--", "data.pack"]).isSuccess)
    XCTAssertEqual(
      try String(contentsOf: repo.url("data.pack"), encoding: .utf8), "LINE1\nline2\nline3\n")
    XCTAssertNil(
      runUnstage(
        git,
        GitPartialUnstage(
          path: "data.pack", originalPath: nil, expectedHead: .blob(oid: headOid("data.pack")),
          expectedIndex: .blob(oid: indexOid("data.pack")),
          selection: .init(oldLines: [0], newLines: [0]))))
    XCTAssertEqual(indexText("data.pack"), "line1\nline2\nline3\n")
  }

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
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: "moved.txt", expectedIndex: .blob(oid: indexOid("moved.txt")),
          expectedWorktree: .digest(try fileDigest("moved.txt")),
          selection: .init(oldLines: [6], newLines: [6]))))
    XCTAssertEqual(indexText("moved.txt"), worktreeEdited)

    let hunks = LineDiff.hunks(old: body, new: worktreeEdited, limit: LineDiff.diff)
    XCTAssertEqual(hunks.count, 2)
    XCTAssertNil(
      runUnstage(
        git,
        GitPartialUnstage(
          path: "moved.txt", originalPath: "old.txt", expectedHead: .blob(oid: headOid("old.txt")),
          expectedIndex: .blob(oid: indexOid("moved.txt")), selection: .hunk(hunks[0]))))
    XCTAssertEqual(
      indexText("moved.txt"), body.replacingOccurrences(of: "line 7", with: "LINE 7"))

    XCTAssertNil(
      runUnstage(
        git,
        GitPartialUnstage(
          path: "moved.txt", originalPath: "old.txt", expectedHead: .blob(oid: headOid("old.txt")),
          expectedIndex: .blob(oid: indexOid("moved.txt")), selection: .hunk(hunks[1]))))
    XCTAssertEqual(indexText("moved.txt"), body)
    let diffCached = repo.git(["diff", "--cached", "--name-status", "-M"]).stdoutText
    XCTAssertTrue(diffCached.contains("R100\told.txt\tmoved.txt"), diffCached)
  }
}
