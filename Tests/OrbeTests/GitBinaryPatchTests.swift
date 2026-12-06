import OrbeTestSupport
import XCTest

@testable import Orbe

/// `GitBinaryPatch` の単体・実 git テスト——C-quoting・zlib+base85 `literal`・SHA-1/SHA-256 対応・
/// CAS 不一致 stderr の `.contentMismatch` 分類。
final class GitBinaryPatchTests: OrbeTestCase {
  func testCQuotingEscapesControlQuotesBackslashAndNonASCII() {
    XCTAssertEqual(GitBinaryPatch.cQuote("a/plain.txt"), "\"a/plain.txt\"")
    XCTAssertEqual(
      GitBinaryPatch.cQuote("a/dir with space/\"q\"\\b\tn\nr.txt"),
      "\"a/dir with space/\\\"q\\\"\\\\b\\tn\\nr.txt\"")
    XCTAssertEqual(GitBinaryPatch.cQuote("a/が.txt"), "\"a/\\343\\201\\214.txt\"")
  }

  func testCreateModifyAndDeleteApplyOnSHA1AndSHA256Repositories() throws {
    for objectFormat in ["sha1", "sha256"] {
      let dir = TestScratch.caseDir.appendingPathComponent(
        "binpatch-\(objectFormat)-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let run = { (args: [String], stdin: Data?) -> GitRunner.Output in
        GitRunner.shared.runSync(args, cwd: dir.path, stdin: stdin)
      }
      XCTAssertTrue(
        run(["init", "-q", "-b", "main", "--object-format=\(objectFormat)"], nil).isSuccess)

      let longPayload = Data(
        (0..<200).map { "line \($0): payload with symbols !@#$\n" }.joined().utf8)
      let oid1 = run(["hash-object", "-w", "--stdin"], longPayload).stdoutText
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let oid2 = run(["hash-object", "-w", "--stdin"], Data()).stdoutText
        .trimmingCharacters(in: .whitespacesAndNewlines)
      XCTAssertEqual(oid1.count, objectFormat == "sha256" ? 64 : 40)

      let path = "dir/日本語 \"name\"\t1.txt"
      let create = GitBinaryPatch.encode(
        path: path, operation: .create(mode: "100755", newOid: oid1, newRawBytes: longPayload))
      XCTAssertTrue(run(["apply", "--cached", "-p1", "--whitespace=nowarn"], create).isSuccess)
      XCTAssertEqual(run(["cat-file", "blob", ":" + path], nil).stdout, longPayload)

      // 既に存在するパスへの create は CAS 不一致（.contentMismatch）
      let dup = run(["apply", "--cached", "-p1", "--whitespace=nowarn"], create)
      XCTAssertEqual(GitBinaryPatch.classifyApplyFailure(dup), .contentMismatch)

      let modify = GitBinaryPatch.encode(
        path: path,
        operation: .modify(mode: "100755", oldOid: oid1, newOid: oid2, newRawBytes: Data()))
      XCTAssertTrue(run(["apply", "--cached", "-p1", "--whitespace=nowarn"], modify).isSuccess)
      XCTAssertEqual(run(["cat-file", "blob", ":" + path], nil).stdout, Data())

      // oldOid 不一致の modify は CAS 不一致（.contentMismatch）
      let stale = run(["apply", "--cached", "-p1", "--whitespace=nowarn"], modify)
      XCTAssertEqual(GitBinaryPatch.classifyApplyFailure(stale), .contentMismatch)

      let delete = GitBinaryPatch.encode(
        path: path, operation: .delete(mode: "100755", oldOid: oid2))
      XCTAssertTrue(run(["apply", "--cached", "-p1", "--whitespace=nowarn"], delete).isSuccess)
      XCTAssertTrue(run(["ls-files", "-s", "-z"], nil).stdout.isEmpty)

      // 不在パスへの delete は CAS 不一致（.contentMismatch）
      let missing = run(["apply", "--cached", "-p1", "--whitespace=nowarn"], delete)
      XCTAssertEqual(GitBinaryPatch.classifyApplyFailure(missing), .contentMismatch)
    }
  }

  func testClassifyApplyFailureDistinguishesCancelMismatchAndOtherErrors() {
    let cancelled = GitRunner.Output(
      status: -1, stdout: Data(), stderr: Data(), ending: .cancelled, exited: false)
    XCTAssertEqual(GitBinaryPatch.classifyApplyFailure(cancelled), .cancelled)

    let lockErr = GitRunner.Output(
      status: 128, stdout: Data(),
      stderr: Data("fatal: Unable to create '.git/index.lock': File exists.\n".utf8),
      ending: .completed, exited: true)
    guard case .reason(let text) = GitBinaryPatch.classifyApplyFailure(lockErr) else {
      return XCTFail("index.lock は .reason を期待")
    }
    XCTAssertTrue(text.contains("index.lock"))
  }
}
