import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class GitRepoStagedLinesTests: OrbeTestCase {
  private func counts(_ temp: TempGitRepo) -> GitLineCounts? {
    var opened: GitRepo?
    GitRepo.open(cwd: temp.root) { opened = $0.repo }
    pumpMain(until: { opened != nil }, "開く")
    var result: GitLineCounts??
    opened?.stagedLineCounts { result = .some($0) }
    pumpMain(until: { result != nil }, "行数が読める")
    return result ?? nil
  }

  func testTheStagedChangesOfEveryFileAreSummedAndABinaryCountsZero() throws {
    let temp = try TempGitRepo()
    try temp.write("a.txt", "two\nthree\n")
    try temp.write("b.txt", "1\n2\n3\n")
    try Data([0, 1, 2, 0]).write(to: temp.dir.appendingPathComponent("bin.dat"))
    XCTAssertTrue(temp.git(["add", "-A"]).isSuccess)
    try temp.write("a.txt", "two\nthree\nunstaged\n")

    XCTAssertEqual(counts(temp), GitLineCounts(added: 5, deleted: 1))
  }

  func testARenameOnlyCountsZeroEvenWithRenameDetectionTurnedOff() throws {
    let temp = try TempGitRepo()
    XCTAssertTrue(temp.git(["config", "diff.renames", "false"]).isSuccess)
    XCTAssertTrue(temp.git(["mv", "a.txt", "moved.txt"]).isSuccess)

    XCTAssertEqual(counts(temp), GitLineCounts(added: 0, deleted: 0))
  }

  func testBeforeTheFirstCommitTheStagedLinesCountAsAdded() throws {
    let temp = try TempGitRepo(initialCommit: false)
    try temp.write("x.txt", "1\n2\n")
    XCTAssertTrue(temp.git(["add", "x.txt"]).isSuccess)

    XCTAssertEqual(counts(temp), GitLineCounts(added: 2, deleted: 0))
  }
}
