import XCTest

@testable import Orbe

final class GitHubPullRequestHeadTests: OrbeTestCase {

  private let feat = GitHubBranchRef(repo: GitHubRepoName(nameWithOwner: "me/r"), branch: "feat")

  private func branchPR(repository: String) throws -> GitHubBranchPR {
    let json = """
      [{"number":1,"state":"open","base":{"ref":"main"},
        "head":{"ref":"feat","repo":\(repository),"user":{"login":"me"}}}]
      """
    return try XCTUnwrap(GitHubCLI.decodeBranchPullRequests(from: Data(json.utf8))?.first)
  }

  func testBranchPRHeadUsesTheRepositoryOwnerAndName() throws {
    let repository = #"{"name":"R","owner":{"login":"Me"}}"#
    XCTAssertEqual(try branchPR(repository: repository).head, feat)
  }

  func testBranchPRWithoutAnIdentifiableRepositoryHasNoHead() throws {
    XCTAssertNil(try branchPR(repository: "null").head)
    XCTAssertNil(try branchPR(repository: #"{"name":"r","owner":null}"#).head)
    XCTAssertNil(try branchPR(repository: #"{"owner":{"login":"me"}}"#).head)
  }
}
