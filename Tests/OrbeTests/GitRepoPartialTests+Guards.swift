import CryptoKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `GitRepo` 部分操作の片側 BOM 境界および危険パス拒否テスト。
extension GitRepoPartialTests {
  /// 片側 UTF-8 BOM の空ファイル対 `\n` 始まりファイルで、一部選択は基準側 BOM を保ち、
  /// 全ハンク適用で相手側全文と一致したら相手側 BOM を採る。
  func testOneSidedBOMHandlesLeadingNewlineAgainstEmpty() throws {
    let git = try repo.open()
    let bom = Data([0xEF, 0xBB, 0xBF])

    try (bom + Data("\nhello\n".utf8)).write(to: repo.url("lead-empty.txt"))
    XCTAssertTrue(repo.git(["add", "lead-empty.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "lead"]).isSuccess)
    try Data().write(to: repo.url("lead-empty.txt"))

    // 一部行だけなら基準側 BOM を維持する。
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: "lead-empty.txt", expectedIndex: .blob(oid: indexOid("lead-empty.txt")),
          expectedWorktree: .digest(try fileDigest("lead-empty.txt")),
          selection: .init(oldLines: [1]))))
    XCTAssertEqual(indexRawBytes("lead-empty.txt"), bom + Data("\n".utf8))

    // 残りの全ハンクをステージして空へ一致させたら相手側（BOM なし）を採用し 3 バイトの BOM ゴミを残さない。
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: "lead-empty.txt", expectedIndex: .blob(oid: indexOid("lead-empty.txt")),
          expectedWorktree: .digest(try fileDigest("lead-empty.txt")),
          selection: .init(oldLines: [1]))))
    XCTAssertEqual(indexRawBytes("lead-empty.txt"), Data())
    XCTAssertTrue(repo.git(["diff", "--", "lead-empty.txt"]).stdoutText.isEmpty)

    // 逆向き: old = "", new = BOM + "\nhello\n" の全ハンク（1..<3）ステージで相手側 BOM を採用する。
    try (bom + Data("\nhello\n".utf8)).write(to: repo.url("lead-empty.txt"))
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: "lead-empty.txt", expectedIndex: .blob(oid: indexOid("lead-empty.txt")),
          expectedWorktree: .digest(try fileDigest("lead-empty.txt")),
          selection: .init(newLines: [1, 2]))))
    XCTAssertEqual(indexRawBytes("lead-empty.txt"), bom + Data("\nhello\n".utf8))
    XCTAssertTrue(repo.git(["diff", "--", "lead-empty.txt"]).stdoutText.isEmpty)
  }

  /// 片側 UTF-8 BOM で未変更 0 行目や空側ダミー 0 行目が選択に含まれても BOM を誤反転させない。
  func testOneSidedBOMIgnoresUnchangedAndDummyFirstLine() throws {
    let git = try repo.open()
    let bom = Data([0xEF, 0xBB, 0xBF])

    try (bom + Data("same\nold\n".utf8)).write(to: repo.url("unchanged0.txt"))
    XCTAssertTrue(repo.git(["add", "unchanged0.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "unchanged0"]).isSuccess)
    try Data("same\nnew\n".utf8).write(to: repo.url("unchanged0.txt"))
    let oidBefore = indexOid("unchanged0.txt")

    // 未変更 0 行目のみは no-op で index を書き換えない。
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: "unchanged0.txt", expectedIndex: .blob(oid: oidBefore),
          expectedWorktree: .digest(try fileDigest("unchanged0.txt")),
          selection: .init(oldLines: [0], newLines: [0]))))
    XCTAssertEqual(indexOid("unchanged0.txt"), oidBefore)

    // 未変更 0 行目と変更 1 行目を同時選択しても、基準側 BOM を維持する。
    XCTAssertNil(
      runStage(
        git,
        GitPartialStage(
          path: "unchanged0.txt", expectedIndex: .blob(oid: oidBefore),
          expectedWorktree: .digest(try fileDigest("unchanged0.txt")),
          selection: .init(oldLines: [0, 1], newLines: [0, 1]))))
    XCTAssertEqual(indexRawBytes("unchanged0.txt"), bom + Data("same\nnew\n".utf8))

    // old = BOM + "a\nb", new = "" で空側ダミー 0 行目が混ざっても、非空側 0 行目未選択なら BOM 維持。
    let oldDecoded = try XCTUnwrap(GitRepo.DecodedText.decode(bom + Data("a\nb".utf8)))
    let newDecoded = try XCTUnwrap(GitRepo.DecodedText.decode(Data()))
    XCTAssertFalse(
      GitRepo.synthesize(
        old: oldDecoded, new: newDecoded, selection: .init(newLines: [0]), direction: .forward
      ).changed)
    let partialWithDummy = GitRepo.synthesize(
      old: oldDecoded, new: newDecoded, selection: .init(oldLines: [1], newLines: [0]),
      direction: .forward)
    XCTAssertTrue(partialWithDummy.changed)
    if case .present(let bytes) = partialWithDummy.target {
      XCTAssertEqual(bytes, bom + Data("a".utf8))
    } else {
      XCTFail("present を期待")
    }
  }

  /// `.git`（大小無視・入れ子・linked worktree）・NUL バイト・`.`/`..`・空パスは全 3 入口で拒否し内容を変えない。
  func testForbiddenPathsAndLinkedWorktreeDotGitAreRejected() throws {
    let git = try repo.open()
    let sel = LinePatch.Selection(newLines: [0])
    let configBefore = try Data(contentsOf: repo.url(".git/config"))
    let configDigest = GitPartialExpectedWorktree.digest(Data(SHA256.hash(data: configBefore)))
    let forbiddenPaths = [
      "", ".", "..", "../a.txt", "a/../b.txt", "a.txt\0extra",
      ".git", ".git/config", ".GIT/config", "nested/.git/config",
    ]
    for bad in forbiddenPaths {
      XCTAssertEqual(
        runStage(
          git,
          .init(path: bad, expectedIndex: .absent, expectedWorktree: configDigest, selection: sel)),
        .unsupportedForPartial, "stage: \(bad)")
      XCTAssertEqual(
        runDiscard(
          git,
          .init(path: bad, expectedIndex: .absent, expectedWorktree: configDigest, selection: sel)),
        .unsupportedForPartial, "discard: \(bad)")
      XCTAssertEqual(
        runUnstage(
          git,
          .init(
            path: bad, originalPath: nil, expectedHead: .absent, expectedIndex: .absent,
            selection: sel)),
        .unsupportedForPartial, "unstage path: \(bad)")
      XCTAssertEqual(
        runUnstage(
          git,
          .init(
            path: "a.txt", originalPath: bad, expectedHead: .absent, expectedIndex: .absent,
            selection: sel)),
        .unsupportedForPartial, "unstage originalPath: \(bad)")
    }
    XCTAssertEqual(try Data(contentsOf: repo.url(".git/config")), configBefore)

    // linked worktree の `.git` ファイルも部分破棄・部分ステージで拒否される。
    let linkedDir = TestScratch.caseDir.appendingPathComponent("linked-wt-\(UUID().uuidString)")
    XCTAssertTrue(repo.git(["worktree", "add", "-q", "-b", "wt-guard", linkedDir.path]).isSuccess)
    defer { _ = repo.git(["worktree", "remove", "--force", linkedDir.path]) }
    let linkedGit = try openRepo(cwd: linkedDir.path)
    let dotGitURL = linkedDir.appendingPathComponent(".git")
    let dotGitBefore = try Data(contentsOf: dotGitURL)
    let dotGitDigest = GitPartialExpectedWorktree.digest(Data(SHA256.hash(data: dotGitBefore)))
    XCTAssertEqual(
      runDiscard(
        linkedGit,
        .init(path: ".git", expectedIndex: .absent, expectedWorktree: dotGitDigest, selection: sel)),
      .unsupportedForPartial)
    XCTAssertEqual(try Data(contentsOf: dotGitURL), dotGitBefore)
  }
}
