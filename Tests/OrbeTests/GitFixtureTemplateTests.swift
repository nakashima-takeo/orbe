import OrbeTestSupport
import XCTest

@testable import Orbe

final class GitFixtureTemplateTests: OrbeTestCase {
  func testCopyStartsWithItsIndexMatchingTheWorkingTreeEvenRightAfterTheTemplateIsBuilt() throws {
    let template = GitFixtureTemplate(name: "orbe-racy-check") { url in
      try GitFixtureTemplate.git(["init", "-q", "-b", "main"], in: url.path)
      let file = url.appendingPathComponent("a.txt")
      try Data("one\n".utf8).write(to: file)
      try GitFixtureTemplate.git(["add", "-A"], in: url.path)
      try GitFixtureTemplate.git(Self.identity + ["commit", "-qm", "init"], in: url.path)
      try FileManager.default.setAttributes(
        [.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: file.path)
    }
    let copy = TestScratch.caseDir.appendingPathComponent("copy")
    try template.copy(to: copy)

    let diff = git(["diff-files", "--name-only"], in: copy.path)
    XCTAssertTrue(diff.isSuccess, diff.stderrText)
    XCTAssertEqual(diff.stdoutText, "", "index が作業ツリーと食い違うファイル")

    let index = copy.appendingPathComponent(".git/index")
    let before = try indexFile(index)
    XCTAssertTrue(git(["status"], in: copy.path).isSuccess)
    XCTAssertEqual(try indexFile(index), before, "素の git status が index を書き換えた")
  }

  func testRewritingACopyLeavesLaterCopiesAsTheyWere() throws {
    let first = try TempGitRepo()
    let initial = first.head()
    try first.write("b.txt", "two\n")
    XCTAssertTrue(first.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(first.git(["commit", "-qm", "second"]).isSuccess)
    try FileManager.default.removeItem(at: first.dir.appendingPathComponent("a.txt"))
    XCTAssertTrue(first.git(["config", "user.name", "changed"]).isSuccess)

    let second = try TempGitRepo()

    XCTAssertEqual(second.head(), initial, "初期コミットのまま")
    XCTAssertEqual(
      try String(contentsOf: second.dir.appendingPathComponent("a.txt"), encoding: .utf8), "one\n")
    XCTAssertEqual(second.git(["status", "--porcelain"]).stdoutText, "", "作業ツリーも初期コミットのまま")
    XCTAssertEqual(second.git(["config", "user.name"]).stdoutText, "t\n")
  }

  func testCloneInACopyCannotPushToTheTemplateButCanAfterRedirectingOrigin() throws {
    let template = GitFixtureTemplate(name: "orbe-template-check") { url in
      let origin = url.appendingPathComponent("origin.git").path
      let clone = url.appendingPathComponent("clone").path
      try GitFixtureTemplate.git(["init", "-q", "--bare", "-b", "main", origin], in: url.path)
      try GitFixtureTemplate.git(["clone", "-q", origin, clone], in: url.path)
      try GitFixtureTemplate.git(
        Self.identity + ["commit", "-q", "--allow-empty", "-m", "a"], in: clone)
      try GitFixtureTemplate.git(["push", "-q", "origin", "HEAD:main"], in: clone)
    }
    let copy = TestScratch.caseDir.appendingPathComponent("pair")
    try template.copy(to: copy)
    let origin = copy.appendingPathComponent("origin.git").path
    let clone = copy.appendingPathComponent("clone").path
    XCTAssertTrue(
      git(Self.identity + ["commit", "-q", "--allow-empty", "-m", "b"], in: clone).isSuccess)

    XCTAssertFalse(
      git(["push", "-q", "origin", "HEAD:main"], in: clone).isSuccess, "向け直す前は、テンプレートの origin に書けない"
    )

    XCTAssertTrue(git(["remote", "set-url", "origin", origin], in: clone).isSuccess)
    XCTAssertTrue(git(["push", "-q", "origin", "HEAD:main"], in: clone).isSuccess)
    XCTAssertEqual(
      git(["rev-parse", "main"], in: origin).stdoutText,
      git(["rev-parse", "HEAD"], in: clone).stdoutText,
      "複製の中の origin に届く")
  }

  private static let identity = ["-c", "user.email=t@example.com", "-c", "user.name=t"]

  private func indexFile(_ url: URL) throws -> IndexFile {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    return IndexFile(
      contents: try Data(contentsOf: url),
      fileNumber: try XCTUnwrap(attributes[.systemFileNumber] as? Int))
  }

  private struct IndexFile: Equatable {
    let contents: Data
    let fileNumber: Int
  }

  @discardableResult
  private func git(_ args: [String], in cwd: String) -> GitRunner.Output {
    GitRunner.shared.runSync(args, cwd: cwd)
  }
}
