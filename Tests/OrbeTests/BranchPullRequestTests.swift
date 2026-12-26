import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class BranchPullRequestTests: OrbeTestCase {
  var repo: TempGitRepo!
  var lookups: [String] = []
  var answers: [String: GitHubBranchPullRequests.Branch] = [:]
  var exists: Result<Bool, GitHubFailure> = .success(true)
  var content: GitHubPullRequestContent?
  var contentReads = 0
  var holdsLookups = false
  var repositories: [String: GitHubRemoteRepository] = [:]
  var held: [() -> Void] = []
  var publishedChecks: [GitHubBranchRef] = []
  var holdsPublishedChecks = false
  var heldChecks: [(Result<Bool, GitHubFailure>) -> Void] = []
  let me = GitHubRepoName(nameWithOwner: "me/r")

  override func setUpWithError() throws {
    repo = try TempGitRepo()
    lookups = []
    answers = [:]
  }

  var source: PullRequestSource {
    PullRequestSource(
      branchPullRequests: { [unowned self] _, branch, completion in
        lookups.append(branch)
        let answer = { [unowned self] in
          completion(
            GitHubBranchPullRequests(
              ledger: GitHubRemoteLedger.Resolved(repositories: repositories),
              branches: answers[branch].map { [branch: $0] } ?? [:]))
        }
        if holdsLookups { held.append(answer) } else { answer() }
      },
      branchExists: { [unowned self] ref, completion in
        publishedChecks.append(ref)
        if holdsPublishedChecks { heldChecks.append(completion) } else { completion(exists) }
      },
      content: { [unowned self] _, completion in
        contentReads += 1
        completion(content.map { .success($0) } ?? .failure(.reason("")))
      },
      setViewed: { _, _, _, _ in }, review: { _, _ in }, writeReview: { _, _, _, _, _ in },
      reply: { _, _, _, _, _ in },
      results: { _, _ in })
  }

  func watch() -> BranchPullRequest {
    let pullRequest = BranchPullRequest.shared(for: repo.root, source: source)
    pullRequest.beginWatching()
    addTeardownBlock { @MainActor in pullRequest.endWatching() }
    return pullRequest
  }

  func pr(_ number: Int, state: String) -> GitHubBranchPR {
    GitHubBranchPR(
      number: number, headRefName: "feat", state: state, baseRefName: "main", headRepository: me,
      url: "https://github.com/me/r/pull/\(number)")
  }

  func settled(_ pullRequest: BranchPullRequest) {
    pumpMain(until: { pullRequest.answer != .reading }, "答えが出る")
  }

  func testTheDefaultBranchAndDetachedHeadAreNotAsked() {
    let pullRequest = watch()
    settled(pullRequest)
    XCTAssertEqual(pullRequest.answer, .unavailable(.defaultBranch))

    XCTAssertTrue(repo.git(["switch", "-q", "--detach"]).isSuccess)
    pumpMain(until: { pullRequest.answer == .unavailable(.detached) }, "ブランチに居ない")
    XCTAssertEqual(lookups, [])
  }

  func testDefaultBranchEndingInHEADMatchesFullBranchName() {
    repo.addOrigin()
    XCTAssertTrue(repo.git(["branch", "feat/HEAD"]).isSuccess)
    XCTAssertTrue(repo.git(["push", "-q", "origin", "feat/HEAD"]).isSuccess)
    XCTAssertTrue(
      repo.git(["symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/feat/HEAD"])
        .isSuccess)
    XCTAssertTrue(repo.git(["switch", "-q", "feat/HEAD"]).isSuccess)
    let pullRequest = watch()
    settled(pullRequest)
    XCTAssertEqual(pullRequest.answer, .unavailable(.defaultBranch))
    XCTAssertEqual(lookups, [])

    answers["feat"] = .gitHub(GitHubBranchRef(repo: me, branch: "feat"), pullRequests: .success([]))
    XCTAssertTrue(repo.git(["switch", "-q", "main"]).isSuccess)
    XCTAssertTrue(repo.git(["branch", "-D", "feat/HEAD"]).isSuccess)
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    pumpMain(
      until: {
        if case .noPullRequest(let creation) = pullRequest.answer {
          return creation.branch == "feat"
        }
        return false
      }, "末尾 /HEAD の無い feat は既定ブランチと誤認しない")
    XCTAssertEqual(lookups, ["feat"])
  }

  func testWithoutAnOpenPullRequestTheCreationEntryAsksWhetherTheBranchIsPublished() throws {
    repo.addOrigin()
    XCTAssertTrue(repo.git(["remote", "set-head", "origin", "main"]).isSuccess)
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    try commit("b.txt")
    let ref = GitHubBranchRef(repo: me, branch: "feat")
    answers["feat"] = .gitHub(ref, pullRequests: .success([pr(3, state: "CLOSED")]))
    exists = .success(false)
    let pullRequest = watch()
    pumpMain(
      until: {
        if case .noPullRequest(let creation) = pullRequest.answer {
          return creation.published == .no
        }
        return false
      }, "未公開と分かる")
    guard case .noPullRequest(let creation) = pullRequest.answer else {
      return XCTFail("作成の入口の材料")
    }
    XCTAssertEqual(creation.branch, "feat")
    XCTAssertEqual(creation.url, ref.pullRequestCreationURL)
  }

  private func commit(_ name: String) throws {
    try repo.write(name, "\(name)\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", name]).isSuccess)
  }

  func testAnOpenPullRequestIsReadAndTheDriftIsCounted() throws {
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    try repo.write("b.txt", "b\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "b"]).isSuccess)
    let base = repo.git(["rev-parse", "main"]).stdoutText.trimmingCharacters(in: .newlines)
    content = GitHubPullRequestContent(
      nodeID: "PR_1", number: 9, title: "題", url: "https://github.com/me/r/pull/9", isDraft: false,
      state: .open, body: "", author: "me", baseRefName: "main", headRefName: "feat",
      baseCommit: base, headCommit: repo.head(), commitCount: 1, commits: [], files: [])
    answers["feat"] = .gitHub(
      GitHubBranchRef(repo: me, branch: "feat"),
      pullRequests: .success([pr(9, state: "OPEN"), pr(4, state: "OPEN")]))
    let pullRequest = watch()
    pumpMain(until: { pullRequest.drift == .inSync }, "一致")
    XCTAssertEqual(pullRequest.state?.key.id.number, 9, "open の最新")
    XCTAssertEqual(pullRequest.state?.content?.title, "題")

    try repo.write("c.txt", "c\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "c"]).isSuccess)
    pumpMain(
      until: { pullRequest.drift == .diverged(ahead: 1, behind: 0) }, "未 push のコミットを数える")
    XCTAssertEqual(lookups, ["feat"], "HEAD が動いただけなら GitHub に問い合わせない")
  }

  func testAFailedPublishedCheckIsNotReadAsUnpublished() {
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    answers["feat"] = .gitHub(GitHubBranchRef(repo: me, branch: "feat"), pullRequests: .success([]))
    exists = .failure(.unreachable)
    let pullRequest = watch()
    pumpMain(
      until: {
        if case .noPullRequest(let creation) = pullRequest.answer {
          return creation.published == .unknown
        }
        return false
      }, "確かめられない")
  }

  func testAForkPullRequestsCommitsAreFetchedFromTheParentsRemote() throws {
    let parent = GitHubRepoName(nameWithOwner: "up/r")
    repo.addOrigin()
    let main = repo.head()
    let parentBare = repo.dir.path + "-upstream.git"
    let other = repo.dir.path + "-parent-clone"
    for args in [
      ["init", "-q", "--bare", "-b", "main", parentBare],
      ["remote", "add", "upstream", parentBare],
      ["push", "-q", "upstream", "main"], ["clone", "-q", parentBare, other],
      [
        "-C", other, "-c", "user.email=t@e", "-c", "user.name=t", "commit", "-q", "--allow-empty",
        "-m", "pr",
      ],
      ["-C", other, "push", "-q", "origin", "HEAD:refs/heads/pr"],
    ] {
      XCTAssertTrue(repo.git(args).isSuccess, "\(args)")
    }
    let head = repo.git(["-C", other, "rev-parse", "HEAD"]).stdoutText
      .trimmingCharacters(in: .newlines)
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    try repo.write("b.txt", "b\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "b"]).isSuccess)
    repositories = ["origin": .github(me), "upstream": .github(parent)]
    content = GitHubPullRequestContent(
      nodeID: "PR_1", number: 9, title: "題", url: "https://github.com/up/r/pull/9", isDraft: false,
      state: .open, body: "", author: "me", baseRefName: "main", headRefName: "feat",
      baseCommit: main, headCommit: head, commitCount: 1, commits: [], files: [])
    answers["feat"] = .gitHub(
      GitHubBranchRef(repo: me, branch: "feat"),
      pullRequests: .success([
        GitHubBranchPR(
          number: 9, headRefName: "feat", state: "OPEN", baseRefName: "main", headRepository: me,
          url: "https://github.com/up/r/pull/9")
      ]))

    let pullRequest = watch()

    pumpMain(
      until: {
        if case .ready? = pullRequest.state?.bounds { true } else { false }
      }, "親の remote から取って両端が揃う")
    pumpMain(
      until: { pullRequest.drift == .diverged(ahead: 1, behind: 1) }, "取ってきた後に数える")
  }

  func watchAnOpenPullRequest(head: String = "HEAD") throws -> BranchPullRequest {
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    try repo.write("b.txt", "b\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "b"]).isSuccess)
    let base = repo.git(["rev-parse", "main"]).stdoutText.trimmingCharacters(in: .newlines)
    content = pullRequestContent(base: base, head: head)
    answers["feat"] = .gitHub(
      GitHubBranchRef(repo: me, branch: "feat"), pullRequests: .success([pr(9, state: "OPEN")]))
    return watch()
  }

  func pullRequestContent(base: String, head: String = "HEAD") -> GitHubPullRequestContent {
    let headCommit = repo.git(["rev-parse", head]).stdoutText.trimmingCharacters(in: .newlines)
    return GitHubPullRequestContent(
      nodeID: "PR_1", number: 9, title: "題", url: "https://github.com/me/r/pull/9", isDraft: false,
      state: .open, body: "", author: "me", baseRefName: "main", headRefName: "feat",
      baseCommit: base, headCommit: headCommit, commitCount: 1, commits: [], files: [])
  }
}
