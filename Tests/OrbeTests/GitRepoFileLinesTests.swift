import OrbeTestSupport
import XCTest

@testable import Orbe

/// 1 つのファイルの差分の、追加と削除の行数（`GitRepo.lineCounts(of:in:)`）。実 git の一時リポジトリで数える。
///
/// 壊れると何が起きるか: 差分の見出しの `+6 −2` が git の数と食い違う——改行で終わる最後の行の後を 1 行に数える（未追跡の
/// ファイルが毎回 1 多い）、未追跡のファイルに数が出ない、rename して直したファイルを全行の追加に数える、ステージ済みの
/// 差分に作業ツリーだけの変更まで数える。
@MainActor
final class GitRepoFileLinesTests: OrbeTestCase {
  private func counts(_ temp: TempGitRepo, _ path: String, _ diff: GitFileDiff) -> GitLineCounts? {
    var opened: GitRepo?
    GitRepo.open(cwd: temp.root) { opened = $0 }
    pumpMain(until: { opened != nil }, "開く")
    var result: GitLineCounts??
    opened?.lineCounts(of: path, in: diff) { result = .some($0) }
    pumpMain(until: { result != nil }, "行数が読める")
    return result ?? nil
  }

  /// 作業ツリーの差分は index と比べ、未追跡のファイルは全行を追加に数える。どちらも改行で終わる最後の行の後は数えない。
  /// 差分の無いファイルとバイナリのファイルは 0 行。
  func testTheWorkingTreeAndAnUntrackedFileCountAsGitDoes() throws {
    let temp = try TempGitRepo()
    try temp.write("a.txt", "one\ntwo\n")
    XCTAssertTrue(temp.git(["add", "a.txt"]).isSuccess)
    try temp.write("a.txt", "one\nTWO\nthree\n")
    try temp.write("new.txt", "x\ny\n")
    try Data([0, 1, 2, 0]).write(to: temp.dir.appendingPathComponent("bin.dat"))
    try temp.write("same.txt", "s\n")
    XCTAssertTrue(temp.git(["add", "same.txt"]).isSuccess)

    XCTAssertEqual(counts(temp, "a.txt", .workingTree), GitLineCounts(added: 2, deleted: 1))
    XCTAssertEqual(counts(temp, "new.txt", .untracked), GitLineCounts(added: 2, deleted: 0))
    XCTAssertEqual(counts(temp, "bin.dat", .untracked), GitLineCounts(added: 0, deleted: 0))
    XCTAssertEqual(counts(temp, "same.txt", .workingTree), GitLineCounts(added: 0, deleted: 0))
  }

  /// 観測は index を書き換えない。stat だけ変わったファイル（同じ内容で mtime が違う）の作業ツリーの差分を数えても、
  /// キャッシュの更新で index を書き直さないので、利用者の git が index.lock で落ちない。
  func testCountingTheWorkingTreeDoesNotRewriteTheIndex() throws {
    let temp = try TempGitRepo()
    let index = temp.root + "/.git/index"
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSinceNow: -100)], ofItemAtPath: temp.root + "/a.txt")
    let before = try Data(contentsOf: URL(fileURLWithPath: index))

    XCTAssertEqual(counts(temp, "a.txt", .workingTree), GitLineCounts(added: 0, deleted: 0))
    XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: index)), before)
  }

  /// ステージ済みの差分は HEAD と index の差だけを数え、rename したファイルは元のパスの版と比べる。
  func testAStagedRenameCountsAgainstTheOriginalPath() throws {
    let temp = try TempGitRepo()
    try temp.write("old.txt", "1\n2\n3\n4\n")
    XCTAssertTrue(temp.git(["add", "old.txt"]).isSuccess)
    XCTAssertTrue(temp.git(["commit", "-qm", "old"]).isSuccess)
    XCTAssertTrue(temp.git(["mv", "old.txt", "new.txt"]).isSuccess)
    try temp.write("new.txt", "1\n2\n3\n4\n5\n")
    XCTAssertTrue(temp.git(["add", "new.txt"]).isSuccess)
    try temp.write("new.txt", "1\n2\n3\n4\n5\nunstaged\n")

    XCTAssertEqual(
      counts(temp, "new.txt", .staged(originalPath: "old.txt")),
      GitLineCounts(added: 1, deleted: 0))
  }
}
