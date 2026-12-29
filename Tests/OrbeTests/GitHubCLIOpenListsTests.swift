import OrbeTestSupport
import XCTest

@testable import Orbe

final class GitHubCLIOpenListsTests: OrbeTestCase {
  private var dir: URL!
  private let repo = GitHubRepoName(nameWithOwner: "o/n")

  override func setUpWithError() throws {
    dir = TestScratch.caseDir
      .appendingPathComponent("orbe-gh-open-lists-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let path = dir.path
    ShellPATH.shared = ShellPATH(probe: { path })
  }

  private func stageGh(stdout: String = "", exit: Int32 = 0, authExit: Int32 = 0) throws {
    let body = dir.appendingPathComponent("body.json").path
    try stdout.write(toFile: body, atomically: true, encoding: .utf8)
    let log = dir.appendingPathComponent("cwd.log").path
    let script = """
      #!/bin/sh
      if [ "$1" = "auth" ]; then exit \(authExit); fi
      pwd -P >> "\(log)"
      cat "\(body)"
      exit \(exit)
      """
    let gh = dir.appendingPathComponent("gh").path
    try script.write(toFile: gh, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gh)
  }

  private func defaultRepository(root: String) -> Result<
    GitHubRepoName, GitHubRepositoryUnavailable
  >? {
    var answer: Result<GitHubRepoName, GitHubRepositoryUnavailable>?
    let done = expectation(description: "defaultRepository")
    GitHubCLI().defaultRepository(root: root) {
      answer = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 30)
    return answer
  }

  func testDefaultRepositoryIsTheNameGhReportsInTheRoot() throws {
    try stageGh(
      stdout: #"{"nameWithOwner":"Upstream/Orbe","url":"https://github.com/Upstream/Orbe"}"#)
    let root = dir.appendingPathComponent("root")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

    XCTAssertEqual(
      defaultRepository(root: root.path), .success(GitHubRepoName(nameWithOwner: "upstream/orbe")))
    let cwd = try String(contentsOf: dir.appendingPathComponent("cwd.log"), encoding: .utf8)
    XCTAssertTrue(
      cwd.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix(root.path), "root で訊く: \(cwd)")
  }

  func testRepositoryOutsideGitHubDotComIsNotFound() throws {
    try stageGh(stdout: #"{"nameWithOwner":"o/n","url":"https://ghe.example.com/o/n"}"#)
    XCTAssertEqual(defaultRepository(root: dir.path), .failure(.notFound))

    try stageGh(stdout: #"{"nameWithOwner":"o/n"}"#)
    XCTAssertEqual(defaultRepository(root: dir.path), .failure(.notFound))
  }

  func testDefaultRepositoryTellsWhyItIsUnavailable() throws {
    try stageGh(stdout: #"{"nameWithOwner":"o/n","url":"https://github.com/o/n"}"#, authExit: 1)
    XCTAssertEqual(defaultRepository(root: dir.path), .failure(.ghUnauthed))

    try stageGh(stdout: "", exit: 1)
    XCTAssertEqual(defaultRepository(root: dir.path), .failure(.notFound))
  }

  func testReviewRequestQueryAsksGitHubDotComToSearchTheReviewRequests() throws {
    let arguments = GitHubCLI.reviewRequestsArguments(repo)

    XCTAssertTrue(
      zip(arguments, arguments.dropFirst()).contains { $0 == ("--hostname", "github.com") })
    let search = try XCTUnwrap(arguments.first { $0.hasPrefix("q=") }).dropFirst(2)
    XCTAssertEqual(
      Set(search.split(separator: " ")), ["repo:o/n", "is:pr", "is:open", "review-requested:@me"])
    XCTAssertTrue(try XCTUnwrap(arguments.first { $0.hasPrefix("query=") }).contains("first:100"))
  }

  func testReviewRequestsAreReadFromTheResponse() throws {
    try stageGh(
      stdout: #"""
        {"data":{"viewer":{"login":"me"},"search":{"nodes":[{"number":12},{},{"number":7}]}}}
        """#)
    XCTAssertEqual(try reviewRequests(), GitHubReviewRequests(login: "me", numbers: [12, 7]))

    try stageGh(stdout: "", exit: 1)
    XCTAssertNil(try reviewRequests())
  }

  private func reviewRequests() throws -> GitHubReviewRequests? {
    var answer: GitHubReviewRequests??
    let done = expectation(description: "reviewRequests")
    GitHubCLI().reviewRequests(repo: repo) {
      answer = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 30)
    return try XCTUnwrap(answer, "答えが返らない")
  }
}
