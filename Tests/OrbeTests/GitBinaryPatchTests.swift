import OrbeTestSupport
import XCTest

@testable import Orbe

/// `GitBinaryPatch` の実 git 契約テスト——SHA-1 / SHA-256 両リポジトリでの create・modify・delete、
/// 特殊文字パス（空白・引用符・バックスラッシュ・タブ・改行・非 ASCII）の C-quoting、
/// 複数行 base85 `literal`、および 3 種の CAS 不一致 stderr の `.contentMismatch` 分類。
final class GitBinaryPatchTests: OrbeTestCase {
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

      let path = "dir/日本語 \"name\"\\b\t\n\r1.txt"
      let create = GitBinaryPatch.encode(
        path: path, operation: .create(mode: "100755", newOid: oid1, newRawBytes: longPayload))
      XCTAssertTrue(run(["apply", "--cached", "-p1", "--whitespace=nowarn"], create).isSuccess)
      let lsCreate = run(["ls-files", "-s", "-z"], nil).stdout
      XCTAssertTrue(
        lsCreate.range(of: Data(("100755 \(oid1) 0\t" + path).utf8)) != nil,
        "C-quoting 済みパスと mode・OID がそのまま index へ入る")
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

      // index が symlink（120000）へ変わった状態への通常ファイル modify（": wrong type"）も .contentMismatch。
      let symOid = run(["hash-object", "-w", "--stdin"], Data("target".utf8)).stdoutText
        .trimmingCharacters(in: .whitespacesAndNewlines)
      XCTAssertTrue(
        run(["update-index", "--add", "--cacheinfo", "120000,\(symOid),sym.txt"], nil).isSuccess)
      let wrongTypePatch = GitBinaryPatch.encode(
        path: "sym.txt",
        operation: .modify(mode: "100644", oldOid: symOid, newOid: oid2, newRawBytes: Data()))
      let wrongTypeOut = run(["apply", "--cached", "-p1", "--whitespace=nowarn"], wrongTypePatch)
      XCTAssertTrue(wrongTypeOut.stderrText.contains(": wrong type"), wrongTypeOut.stderrText)
      XCTAssertEqual(GitBinaryPatch.classifyApplyFailure(wrongTypeOut), .contentMismatch)
    }
  }
}
