import OrbeEditorCore
import XCTest

@testable import Orbe

/// `GitRepo` 部分操作の CRLF・`core.autocrlf`・`.gitattributes`・`has_crlf_in_index` テスト——
/// 特に現在 index 基準（HEAD と index の改行差異・`A.` 部分解除・明示 `text` との境界）と checkout 往復。
extension GitRepoPartialTests {
  func testCRLFWithAttributesAutocrlfAndDiscardCheckoutRoundTrip() throws {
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
    XCTAssertEqual(indexRawBytes("a.crlf"), Data("ONE\ntwo\nthree\n".utf8))
    XCTAssertEqual(indexText("a.crlf"), "ONE\r\ntwo\r\nthree\r\n")

    // 部分破棄は index の smudged（CRLF）で 3 行目だけを戻し、checkout 往復後に差分ゼロになる。
    XCTAssertNil(
      runDiscard(
        git,
        GitPartialDiscard(
          path: "a.crlf", expectedIndex: .blob(oid: indexOid("a.crlf")),
          expectedWorktree: .digest(try fileDigest("a.crlf")),
          selection: .init(oldLines: [2], newLines: [2]))))
    XCTAssertEqual(try Data(contentsOf: repo.url("a.crlf")), Data("ONE\r\ntwo\r\nthree\r\n".utf8))
    XCTAssertTrue(repo.git(["checkout", "--", "a.crlf"]).isSuccess)
    XCTAssertTrue(repo.git(["diff", "--", "a.crlf"]).stdoutText.isEmpty)

    // core.autocrlf=true（属性なし未追跡 CRLF）は LF 正規化して格納し、checkout で CRLF に往復する。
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
    XCTAssertTrue(repo.git(["checkout", "--", "auto.log"]).isSuccess)
    XCTAssertEqual(try Data(contentsOf: repo.url("auto.log")), Data("x\r\n".utf8))
  }

  /// `has_crlf_in_index` の属性境界（ステージ）: `text=auto eol=crlf` では既存 index の生 CRLF を保ち、
  /// 明示 `text` では LF へ正規化する。
  func testHasCRLFInIndexRespectsTextAutoVsExplicitTextOnStage() throws {
    XCTAssertTrue(repo.git(["config", "core.autocrlf", "false"]).isSuccess)
    try repo.write("legacy.dat", "alpha\r\nbeta\r\ngamma\r\n")
    try repo.write("strict.txt", "alpha\r\nbeta\r\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "legacy"]).isSuccess)
    try repo.write(".gitattributes", "*.dat text=auto eol=crlf\n*.txt text\n")

    let git = try repo.open()
    try repo.write("legacy.dat", "ALPHA\r\nbeta\r\nGAMMA\r\n")
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: "legacy.dat", expectedIndex: .blob(oid: indexOid("legacy.dat")),
          expectedWorktree: .digest(try fileDigest("legacy.dat")),
          selection: .init(oldLines: [0], newLines: [0]))))
    XCTAssertEqual(indexRawBytes("legacy.dat"), Data("ALPHA\r\nbeta\r\ngamma\r\n".utf8))

    try repo.write("strict.txt", "ALPHA\r\nbeta\r\n")
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: "strict.txt", expectedIndex: .blob(oid: indexOid("strict.txt")),
          expectedWorktree: .digest(try fileDigest("strict.txt")),
          selection: .init(oldLines: [0], newLines: [0]))))
    XCTAssertEqual(indexRawBytes("strict.txt"), Data("ALPHA\nbeta\n".utf8))
  }

  /// `has_crlf_in_index` は HEAD ではなく書き換え前の現在 index を基準に判定する——
  /// `A.`（HEAD 不在）の部分解除、および HEAD と index の改行が異なる 2 パターンの部分解除。
  func testHasCRLFInIndexUsesCurrentIndexNotHeadOnUnstage() throws {
    XCTAssertTrue(repo.git(["config", "core.autocrlf", "false"]).isSuccess)
    try repo.write("head_lf.dat", "a\nb\nc\n")
    try repo.write("head_crlf.dat", "a\r\nb\r\nc\r\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "base"]).isSuccess)

    try repo.write("added.dat", "u1\r\nu2\r\n")
    try repo.write("head_lf.dat", "A\r\nb\r\nC\r\n")
    try repo.write("head_crlf.dat", "A\nb\nC\n")
    XCTAssertTrue(repo.git(["add", "added.dat", "head_lf.dat", "head_crlf.dat"]).isSuccess)
    try repo.write(".gitattributes", "*.dat text=auto eol=crlf\n")

    let git = try repo.open()
    // A. 新規生 CRLF の部分解除: HEAD 不在でも現在 index の生 CRLF を保つ。
    XCTAssertNil(
      runUnstage(
        git,
        GitPartialUnstage(
          path: "added.dat", originalPath: nil, expectedHead: .absent,
          expectedIndex: .blob(oid: indexOid("added.dat")), selection: .init(newLines: [1]))))
    XCTAssertEqual(indexRawBytes("added.dat"), Data("u1\r\n".utf8))

    // HEAD=LF / index=生 CRLF の部分解除: 現在 index の生 CRLF を保つ。
    XCTAssertNil(
      runUnstage(
        git,
        GitPartialUnstage(
          path: "head_lf.dat", originalPath: nil, expectedHead: .blob(oid: headOid("head_lf.dat")),
          expectedIndex: .blob(oid: indexOid("head_lf.dat")),
          selection: .init(oldLines: [2], newLines: [2]))))
    XCTAssertEqual(indexRawBytes("head_lf.dat"), Data("A\r\nb\r\nc\r\n".utf8))

    // HEAD=生 CRLF / index=LF の部分解除: 現在 index は LF なので LF 正規化を保つ。
    XCTAssertNil(
      runUnstage(
        git,
        GitPartialUnstage(
          path: "head_crlf.dat", originalPath: nil,
          expectedHead: .blob(oid: headOid("head_crlf.dat")),
          expectedIndex: .blob(oid: indexOid("head_crlf.dat")),
          selection: .init(oldLines: [2], newLines: [2]))))
    XCTAssertEqual(indexRawBytes("head_crlf.dat"), Data("A\nb\nc\n".utf8))
  }
}
