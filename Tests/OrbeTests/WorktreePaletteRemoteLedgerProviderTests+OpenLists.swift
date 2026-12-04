import OrbeTestSupport
import XCTest

@testable import Orbe

/// worktree パレットが open な Issue・PR の一覧（タスク画面と共有する置き場 `GitHubOpenLists`）を読む経路。本体の worktree を基点に
/// 置き場を開き、届いた一覧を一覧の元の GitHub の部分へ反映し、PR の用意の仕方を決め、Branches の行に PR を重ねる。
///
/// 壊れると何が起きるか: パレットに Issue・PR が出ない、または置き場の更新が届いても再描画しない。別の worktree から
/// 開くと別の基点で解決し直す。他人の fork の同名ブランチの PR が、未 checkout のブランチやリモートブランチの行に付く。
extension WorktreePaletteRemoteLedgerProviderTests {
  /// 置き場を開いた基点を記録し、1 つの PR 一覧を、テストが `deliver()` を呼んだときに返す（gh と同じく、置き場を
  /// 開いた後に届く）。
  private final class Store {
    private(set) var roots: [String] = []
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
              page(kind == .pr ? self.pullRequests : [])
              finished(true)
            }
          },
          reviewRequests: { _, _ in }, addSelf: { _, _, _, _ in }),
        viewer: viewer)
    }
  }

  private func pullRequest(_ number: Int, head: String, from repository: String)
    -> GitHubOpenItem
  {
    GitHubOpenItem(
      number: number, title: "pr \(number)", updatedAt: Date(timeIntervalSince1970: 0),
      author: "someone", bodyText: "", assignees: [], labels: [],
      pullRequest: .init(
        isDraft: false, review: nil, checks: nil, reviewers: [], teams: [], headRefName: head,
        headRepository: GitHubRepoName(nameWithOwner: repository), baseRefName: "main",
        additions: 0, deletions: 0))
  }

  /// 本体以外の worktree から開いても、基点は本体の worktree。届いた PR は、未 checkout のローカルブランチと
  /// リモートブランチのうち、head がリポジトリまで等しい行にだけ重なり、用意の仕方も決まる。
  func testOpenListsAreReadFromTheMainWorktreeAndOverlayOnlyMatchingHeads() throws {
    addRemote("origin", "me/r")
    try answer("me/r", found: "me/r")
    XCTAssertTrue(git(["branch", "feat"]).isSuccess)
    XCTAssertTrue(git(["branch", "fork-only"]).isSuccess)
    XCTAssertTrue(git(["update-ref", "refs/remotes/origin/topic", "HEAD"]).isSuccess)
    let worktree = try addWorktree("wt-busy", branch: "busy")
    let store = Store()
    store.pullRequests = [
      pullRequest(7, head: "fork-only", from: "stranger/r"),
      pullRequest(6, head: "topic", from: "me/r"),
      pullRequest(5, head: "feat", from: "me/r"),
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
    XCTAssertEqual(gitHub.pullRequests.items?.map(\.number), [7, 6, 5])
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
}
