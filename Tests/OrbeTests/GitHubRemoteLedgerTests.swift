import XCTest

@testable import Orbe

final class GitHubRemoteLedgerTests: OrbeTestCase {

  private let mine = GitHubRepoName(nameWithOwner: "me/r")
  private let base = GitHubRepoName(nameWithOwner: "base/r")

  private func settled(_ repositories: [String: GitHubRemoteRepository])
    -> GitHubRemoteLedger.Resolved
  {
    GitHubRemoteLedger.Resolved(repositories: repositories)
  }

  private func branch(_ name: String, pushRemote: String?) -> GitBranch {
    GitBranch(name: name, relativeDate: "", upstream: nil, pushRemote: pushRemote)
  }

  func testLedgerSettlesOnlyWhenEveryGitHubRemoteHasAnAnswer() {
    let remotes = [
      "origin": "git@github.com:me/r.git", "upstream": "https://github.com/base/r.git",
      "local": "/srv/mirror.git",
    ]
    XCTAssertEqual(
      GitHubRemoteLedger(remotes: remotes, answers: [mine: .found(mine)]),
      .pending, "答えの無い GitHub の remote が残っている間は未確定")

    XCTAssertEqual(
      GitHubRemoteLedger(
        remotes: remotes, answers: [mine: .found(mine), base: .unverified]),
      .settled(settled(["origin": .github(mine), "upstream": .unverified, "local": .notGitHub])),
      "確かめられない remote は「GitHub でない」と分けて確定する")
  }

  func testGitHubURLWithoutARepositoryNameIsUnverified() {
    XCTAssertEqual(
      GitHubRemoteLedger(
        remotes: ["origin": "git@github.com:me/r.git", "odd": "https://github.com/"],
        answers: [mine: .found(mine)]),
      .settled(settled(["origin": .github(mine), "odd": .unverified])))
  }

  func testRenamedRemoteIsIdentifiedByItsCanonicalName() {
    let old = GitHubRepoName(nameWithOwner: "me/old-name")
    let ledger = GitHubRemoteLedger(
      remotes: ["origin": "https://github.com/me/old-name.git"], answers: [old: .found(mine)])
    guard case .settled(let resolved) = ledger else { return XCTFail("答えが揃えば確定する") }
    let identities = GitHubBranchIdentities(
      resolved: resolved, localBranches: [branch("feat", pushRemote: "origin")])
    XCTAssertEqual(identities.local("feat"), .ref(GitHubBranchRef(repo: mine, branch: "feat")))
  }

  func testLocalBranchIsItsPushRemoteRepositoryAndLocalName() {
    let identities = GitHubBranchIdentities(
      resolved: settled(["origin": .github(base), "mine": .github(mine)]),
      localBranches: [branch("feat", pushRemote: "mine"), branch("topic", pushRemote: "origin")])
    XCTAssertEqual(
      identities.local("feat"), .ref(GitHubBranchRef(repo: mine, branch: "feat")),
      "fork へ push する行は fork のブランチ")
    XCTAssertEqual(identities.local("topic"), .ref(GitHubBranchRef(repo: base, branch: "topic")))
  }

  func testLocalBranchWithoutAPushRemoteIsOriginsSameNamedBranch() {
    let identities = GitHubBranchIdentities(
      resolved: settled(["origin": .github(mine), "upstream": .github(base)]),
      localBranches: [branch("feat", pushRemote: nil), branch("stacked", pushRemote: ".")])
    XCTAssertEqual(identities.local("feat"), .ref(GitHubBranchRef(repo: mine, branch: "feat")))
    XCTAssertEqual(
      identities.local("stacked"), .ref(GitHubBranchRef(repo: mine, branch: "stacked")))
  }

  func testLocalBranchOnAnUnusablePushRemoteIsNotReadAsOrigin() {
    let identities = GitHubBranchIdentities(
      resolved: settled([
        "origin": .github(mine), "mirror": .notGitHub, "gone": .unverified,
      ]),
      localBranches: [
        branch("a", pushRemote: "mirror"), branch("b", pushRemote: "gone"),
        branch("c", pushRemote: "https://github.com/me/r.git"),
        branch("d", pushRemote: "removed"),
      ])
    XCTAssertEqual(identities.local("a"), .notGitHub)
    XCTAssertEqual(identities.local("b"), .unverified)
    XCTAssertEqual(identities.local("c"), .unverified, "URL を直接書いた remote")
    XCTAssertEqual(identities.local("d"), .unverified, "存在しない remote")
  }

  func testRemoteBranchIdentitySplitsCombiningMarkSlashByUnicodeScalar() throws {
    let prepend = GitHubRepoName(nameWithOwner: "other/r")
    let remotes = ["origin", "origin\u{0600}"]
    let identities = GitHubBranchIdentities(
      resolved: settled(["origin": .github(mine), "origin\u{0600}": .github(prepend)]),
      localBranches: [])

    XCTAssertEqual(
      identities.remote(
        try XCTUnwrap(GitRemoteBranchRef.matching("origin/\u{0301}feat", in: remotes))),
      .ref(GitHubBranchRef(repo: mine, branch: "\u{0301}feat")))
    XCTAssertEqual(
      identities.remote(
        try XCTUnwrap(GitRemoteBranchRef.matching("origin/\u{0301}feat/sub", in: remotes))),
      .ref(GitHubBranchRef(repo: mine, branch: "\u{0301}feat/sub")))
    XCTAssertEqual(
      identities.remote(
        try XCTUnwrap(GitRemoteBranchRef.matching("origin\u{0600}/other", in: remotes))),
      .ref(GitHubBranchRef(repo: prepend, branch: "other")))
    XCTAssertNil(GitRemoteBranchRef.matching("plain", in: remotes))
    XCTAssertNil(GitRemoteBranchRef.matching("origin/", in: remotes))
    XCTAssertEqual(
      identities.remote(GitRemoteBranchRef(remote: "unknown", branch: "\u{0301}feat")),
      .unverified)
  }

  func testRemoteBranchIdentityUsesStructuredSlashedRemoteAndBranchName() {
    let team = GitHubRepoName(nameWithOwner: "team/r")
    let fork = GitHubRepoName(nameWithOwner: "team/fork-r")
    let identities = GitHubBranchIdentities(
      resolved: settled(["team": .github(team), "team/upstream": .github(fork)]),
      localBranches: [])

    XCTAssertEqual(
      identities.remote(GitRemoteBranchRef(remote: "team/upstream", branch: "feat")),
      .ref(GitHubBranchRef(repo: fork, branch: "feat")))
    XCTAssertEqual(
      identities.remote(GitRemoteBranchRef(remote: "team/upstream", branch: "release/HEAD")),
      .ref(GitHubBranchRef(repo: fork, branch: "release/HEAD")))
    XCTAssertEqual(
      identities.remote(GitRemoteBranchRef(remote: "team", branch: "upstream/feat")),
      .ref(GitHubBranchRef(repo: team, branch: "upstream/feat")))
  }
}
