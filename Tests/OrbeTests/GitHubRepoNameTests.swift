import XCTest

@testable import Orbe

final class GitHubRepoNameTests: OrbeTestCase {

  func testGitHubRemoteURLFormsReadAsOwnerAndName() {
    let forms = [
      "https://github.com/o/r",
      "https://github.com/o/r.git",
      "https://github.com/o/r/",
      "https://user@github.com/o/r",
      "git@github.com:o/r",
      "git@github.com:o/r.git",
      "git@github.com-work:o/r.git",
      "ssh://git@github.com/o/r.git",
      "ssh://git@github.com:22/o/r.git",
      "ssh://git@ssh.github.com:443/o/r.git",
    ]
    for url in forms {
      XCTAssertEqual(
        GitHubRepoName(remoteURL: url), GitHubRepoName(nameWithOwner: "o/r"), "\(url) を o/r と読む")
    }
  }

  func testNonGitHubOrIncompleteURLHasNoName() {
    for url in [
      "https://gitlab.com/o/r.git", "git@bitbucket.org:o/r.git", "/tmp/origin.git",
      "https://github.com/o", "https://github.com/",
    ] {
      XCTAssertNil(GitHubRepoName(remoteURL: url), "\(url) は GitHub のリポジトリ名にならない")
    }
  }

  func testNamesFromURLAndFromGitHubAreEqualRegardlessOfCase() {
    let answered = GitHubRepoName(nameWithOwner: "Owner/Repo")
    XCTAssertEqual(GitHubRepoName(remoteURL: "git@github.com:OWNER/repo.git"), answered)
    XCTAssertEqual(GitHubRepoName(owner: "owner", name: "REPO"), answered)
  }

  func testGitHubDotComHostsAreGitHub() {
    for url in [
      "git@work.github.com:o/r.git",
      "ssh://git@work.github.com/o/r.git",
      "HTTPS://GitHub.COM/o/r",
    ] {
      XCTAssertTrue(GitHubRepoName.isGitHub(remoteURL: url), "\(url) は github.com")
    }
  }

  func testOtherHostsAndLocalPathsAreNotGitHub() {
    for url in [
      "https://github.company.com/o/n",
      "git@github.company.com:o/n.git",
      "ssh://git@github.company.com/o/n.git",
      "ssh://git@github.company.com:22/o/n.git",
      "https://github.com.evil.example/o/n",
      "https://github.com-work/o/n",
      "https://work.github.com/o/n",
      "/tmp/github.com/o/r.git",
    ] {
      XCTAssertFalse(GitHubRepoName.isGitHub(remoteURL: url), "\(url) は github.com ではない")
    }
  }
}
