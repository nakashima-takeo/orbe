import OrbeTestSupport
import XCTest

@testable import Orbe

extension WorktreePaletteRemoteLedgerProviderTests {
  private final class Store {
    private(set) var roots: [String] = []
    var issues: [GitHubOpenItem] = []
    var pullRequests: [GitHubOpenItem] = []
    let viewer = GitHubViewer(login: "me")
    private var pending: [() -> Void] = []

    func deliver() {
      let deliveries = pending
      pending = []
      deliveries.forEach { $0() }
    }

    func lists() -> GitHubOpenLists {
      GitHubOpenLists(
        source: GitHubOpenLists.Source(
          defaultRepository: { root, completion in
            self.roots.append(root)
            completion(.success(GitHubRepoName(nameWithOwner: "me/r")))
          },
          openItems: { _, kind, page, finished in
            self.pending.append {
              page(kind == .pr ? self.pullRequests : self.issues)
              finished(true)
            }
          },
          reviewRequests: { _, _ in }),
        viewer: viewer)
    }
  }

  private func item(
    _ number: Int, updated: TimeInterval, pullRequest: GitHubOpenItem.PullRequest? = nil
  ) -> GitHubOpenItem {
    GitHubOpenItem(
      number: number, title: "item \(number)", updatedAt: Date(timeIntervalSince1970: updated),
      author: "someone", bodyText: "", assignees: [], labels: [], pullRequest: pullRequest)
  }

  private func pullRequest(
    _ number: Int, updated: TimeInterval, head: String, from repository: String
  ) -> GitHubOpenItem {
    item(
      number, updated: updated,
      pullRequest: .init(
        isDraft: false, review: nil, checks: nil, headRefName: head,
        headRepository: GitHubRepoName(nameWithOwner: repository), baseRefName: "main",
        additions: 0, deletions: 0))
  }

  func testOpenListsAreReadFromTheMainWorktreeAndOverlayOnlyMatchingHeads() throws {
    addRemote("origin", "me/r")
    try answer("me/r", found: "me/r")
    XCTAssertTrue(git(["branch", "feat"]).isSuccess)
    XCTAssertTrue(git(["branch", "fork-only"]).isSuccess)
    XCTAssertTrue(git(["update-ref", "refs/remotes/origin/topic", "HEAD"]).isSuccess)
    let worktree = try addWorktree("wt-busy", branch: "busy")
    let store = Store()
    store.issues = [item(9, updated: 1), item(8, updated: 2)]
    store.pullRequests = [
      pullRequest(7, updated: 1, head: "fork-only", from: "stranger/r"),
      pullRequest(6, updated: 1, head: "topic", from: "me/r"),
      pullRequest(5, updated: 2, head: "feat", from: "me/r"),
    ]
    let model = WorktreePaletteModel()
    let provider = WorktreePaletteDataProvider(
      cwd: worktree, model: model, localization: LocalizationStore(language: .ja),
      worktreeTemplate: WorktreePathTemplate.defaultTemplate, gitHub: GitHubCLI(),
      openLists: store.lists(), viewer: store.viewer)

    provider.load()
    XCTAssertTrue(
      waitUntil(20) {
        guard case .settled = provider.facts.remoteLedger else { return false }
        return model.source.repository?.gitHub.repo == mine && provider.facts.remoteFetchLanded
          && model.classification != nil && !provider.classificationPending
      }, "前提: 台帳・fetch・掃除の分類が着地し、置き場がリポジトリを解決している")
    store.deliver()
    XCTAssertTrue(
      waitUntil(20) {
        model.source.repository?.gitHub.branchPullRequests[.remote("origin/topic")] != nil
      }, "台帳の確定の後に届いた PR の一覧も、一覧の元に反映する")

    let gitHub = try XCTUnwrap(model.source.repository?.gitHub)
    XCTAssertEqual(store.roots, [root], "基点は本体の worktree")
    XCTAssertEqual(gitHub.repo, mine)
    XCTAssertEqual(gitHub.login, "me")
    XCTAssertEqual(gitHub.issues.items?.map(\.number), [8, 9])
    XCTAssertEqual(gitHub.pullRequests.items?.map(\.number), [5, 7, 6])
    XCTAssertEqual(
      gitHub.branchPullRequests,
      [
        .local("feat"): WorktreeBranchPRSummary(number: 5, state: .open),
        .remote("origin/topic"): WorktreeBranchPRSummary(number: 6, state: .open),
      ], "他人の fork の同名ブランチの PR は重ならない")
    XCTAssertEqual(gitHub.pullRequestPlans[5], .open(.localBranch(name: "feat")))
    XCTAssertEqual(
      gitHub.pullRequestPlans[7],
      .unavailable(.noRemote(GitHubRepoName(nameWithOwner: "stranger/r"))))
  }

  func testOpenListsOverlayPullRequestsOnSlashedRemoteAndHEADSuffixBranches() throws {
    addRemote("origin", "me/r")
    addRemote("team", "team/r")
    XCTAssertTrue(
      git(["config", "remote.team/fork.url", "https://github.com/org/r.git"]).isSuccess)
    try answer("me/r", found: "me/r")
    try answer("team/r", found: "team/r")
    try answer("org/r", found: "org/r")
    XCTAssertTrue(git(["update-ref", "refs/remotes/team/fork/topic", "HEAD"]).isSuccess)
    XCTAssertTrue(
      git(["update-ref", "refs/remotes/team/fork/release/HEAD", "HEAD"]).isSuccess)
    XCTAssertTrue(
      git(["update-ref", "--no-deref", "refs/remotes/team/fork/HEAD", "HEAD"]).isSuccess)
    let store = Store()
    store.pullRequests = [
      pullRequest(10, updated: 3, head: "topic", from: "org/r"),
      pullRequest(11, updated: 2, head: "release/HEAD", from: "org/r"),
      pullRequest(12, updated: 1, head: "HEAD", from: "org/r"),
      pullRequest(13, updated: 1, head: "fork/release/HEAD", from: "team/r"),
    ]
    let model = WorktreePaletteModel()
    let provider = WorktreePaletteDataProvider(
      cwd: root, model: model, localization: LocalizationStore(language: .ja),
      worktreeTemplate: WorktreePathTemplate.defaultTemplate, gitHub: GitHubCLI(),
      openLists: store.lists(), viewer: store.viewer)

    provider.load()
    XCTAssertTrue(
      waitUntil(20) {
        guard case .settled = provider.facts.remoteLedger else { return false }
        return model.source.repository?.gitHub.repo == mine && provider.facts.remoteFetchLanded
          && model.classification != nil && !provider.classificationPending
      })
    store.deliver()
    XCTAssertTrue(
      waitUntil(20) {
        model.source.repository?.gitHub.pullRequests.items?.count == store.pullRequests.count
      })

    let repo = try XCTUnwrap(model.source.repository)
    let branchNames = repo.branches.items.map(\.name)
    XCTAssertTrue(branchNames.contains("team/fork/topic"))
    XCTAssertTrue(branchNames.contains("team/fork/release/HEAD"))
    XCTAssertFalse(branchNames.contains("team/fork/HEAD"))
    XCTAssertEqual(
      repo.gitHub.branchPullRequests,
      [
        .remote("team/fork/topic"): WorktreeBranchPRSummary(number: 10, state: .open),
        .remote("team/fork/release/HEAD"): WorktreeBranchPRSummary(number: 11, state: .open),
      ])
    XCTAssertEqual(
      repo.gitHub.pullRequestPlans[10],
      .open(
        .remoteBranch(
          GitRemoteBranchRef(remote: "team/fork", branch: "topic"), existingWorktree: nil)))
    XCTAssertEqual(
      repo.gitHub.pullRequestPlans[11],
      .open(
        .remoteBranch(
          GitRemoteBranchRef(remote: "team/fork", branch: "release/HEAD"),
          existingWorktree: nil)))
  }
}
