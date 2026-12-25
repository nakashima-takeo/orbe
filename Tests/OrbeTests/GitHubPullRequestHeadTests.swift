import XCTest

@testable import Orbe

final class GitHubPullRequestHeadTests: OrbeTestCase {

  private let feat = GitHubBranchRef(repo: GitHubRepoName(nameWithOwner: "me/r"), branch: "feat")

  private func branchPR(headRepository: String, owner: String) throws -> GitHubBranchPR {
    let json =
      #"{"number":1,"headRefName":"feat","state":"OPEN","baseRefName":"main","#
      + #""headRepository":\#(headRepository),"headRepositoryOwner":\#(owner)}"#
    return try JSONDecoder().decode(GitHubBranchPR.self, from: Data(json.utf8))
  }

  func testBranchPRHeadIsTheSameAcrossGhVersions() throws {
    let owner = #"{"id":"U_1","login":"me"}"#
    let outputs = [
      ("v2.79 以前（nameWithOwner のキーが無い）", #"{"id":"R_1","name":"r"}"#),
      ("v2.80〜2.88（nameWithOwner が空文字）", #"{"id":"R_1","name":"r","nameWithOwner":""}"#),
      ("v2.89 以降", #"{"id":"R_1","name":"r","nameWithOwner":"me/r"}"#),
    ]
    for (label, repository) in outputs {
      XCTAssertEqual(try branchPR(headRepository: repository, owner: owner).head, feat, label)
    }
  }

  func testBranchPRWithoutAHeadRepositoryHasNoHead() throws {
    XCTAssertNil(
      try branchPR(headRepository: "null", owner: #"{"id":"U_1","login":"me"}"#).head,
      "fork だけ削除された PR")
    XCTAssertNil(
      try branchPR(headRepository: "null", owner: #"{"login":""}"#).head, "作者ごと削除された PR")
  }
}
