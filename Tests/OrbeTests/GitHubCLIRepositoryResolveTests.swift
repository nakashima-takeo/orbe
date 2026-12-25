import OrbeTestSupport
import XCTest

@testable import Orbe

final class GitHubCLIRepositoryResolveTests: OrbeTestCase {
  private var dir: URL?

  private enum Output {
    static let found = #"{"data":{"repository":{"nameWithOwner":"vercel/next.js"}}}"#
    static let notFound = """
      {"data":{"repository":null},"errors":[{"type":"NOT_FOUND","path":["repository"],\
      "locations":[{"line":1,"column":30}],"message":"Could not resolve to a Repository with the \
      name 'o/missing'."}]}
      """
    static let invalidVariable = """
      {"errors":[{"extensions":{"value":2048,"problems":[{"path":[],"explanation":"Could not \
      coerce value 2048 to String"}]},"locations":[{"line":1,"column":18}],"message":"Variable \
      $n of type String! was provided invalid value"}]}
      """
  }

  func testQueryPassesOwnerAndNameAsStringsToGitHubDotCom() throws {
    let arguments = GitHubCLI.resolveRepositoryArguments(
      GitHubRepoName(nameWithOwner: "gabrielecirulli/2048"))
    XCTAssertEqual(Array(arguments.prefix(4)), ["api", "graphql", "--hostname", "github.com"])
    for field in ["o=gabrielecirulli", "n=2048"] {
      let index = try XCTUnwrap(arguments.firstIndex(of: field), "\(field) を渡す")
      XCTAssertEqual(arguments[index - 1], "-f", "\(field) は文字列として渡す")
    }
  }

  func testAnswerIsReadFromTheResponseBody() {
    func read(_ text: String) -> GitHubRepositoryResolution {
      GitHubCLI.repositoryResolution(from: Data(text.utf8))
    }
    XCTAssertEqual(
      read(Output.found), .found(GitHubRepoName(nameWithOwner: "vercel/next.js")), "正式名を返す")
    XCTAssertEqual(read(Output.notFound), .unverified, "存在しない（見えない）リポジトリ")
    XCTAssertEqual(read(Output.invalidVariable), .unverified, "存在しない以外のエラー")
    XCTAssertEqual(read(""), .unverified, "出力の無い失敗（起動失敗・打ち切り）")
  }

  func testTheParentOfAForkIsRead() {
    let fork =
      #"{"data":{"repository":{"nameWithOwner":"me/r","parent":{"nameWithOwner":"Up/R"}}}}"#
    let plain = #"{"data":{"repository":{"nameWithOwner":"me/r","parent":null}}}"#
    XCTAssertEqual(
      GitHubCLI.repositoryResolution(from: Data(fork.utf8)),
      .found(GitHubRepoName(nameWithOwner: "me/r"), parent: GitHubRepoName(nameWithOwner: "up/r")))
    XCTAssertEqual(
      GitHubCLI.repositoryResolution(from: Data(plain.utf8)),
      .found(GitHubRepoName(nameWithOwner: "me/r"), parent: nil))
  }

  func testCanonicalNameIsReadDespiteNonZeroExit() throws {
    try stageGh(stdout: Output.found, exit: 1)
    XCTAssertEqual(try resolve("o/r"), .found(GitHubRepoName(nameWithOwner: "vercel/next.js")))
  }

  private func stageGh(stdout: String, exit: Int32) throws {
    let dir = TestScratch.caseDir
      .appendingPathComponent("orbe-gh-resolve-\(UUID().uuidString)")
    self.dir = dir
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let body = dir.appendingPathComponent("body.json").path
    try stdout.write(toFile: body, atomically: true, encoding: .utf8)
    let gh = dir.appendingPathComponent("gh").path
    try "#!/bin/sh\ncat \"\(body)\"\nexit \(exit)\n".write(
      toFile: gh, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gh)
    let path = dir.path
    ShellPATH.shared = ShellPATH(probe: { path })
  }

  private func resolve(_ name: String) throws -> GitHubRepositoryResolution {
    var answer: GitHubRepositoryResolution?
    let done = expectation(description: "resolveRepository")
    GitHubCLI().resolveRepository(
      cwd: try XCTUnwrap(dir).path, name: GitHubRepoName(nameWithOwner: name)
    ) {
      answer = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 30)
    return try XCTUnwrap(answer, "答えが返らない")
  }
}
