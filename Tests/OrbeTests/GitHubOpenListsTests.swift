import XCTest

@testable import Orbe

@MainActor
final class GitHubOpenListsTests: OrbeTestCase {
  private let repo = GitHubRepoName(nameWithOwner: "o/r")
  private let other = GitHubRepoName(nameWithOwner: "o/other")

  private func issue(_ number: Int) -> GitHubOpenItem {
    GitHubOpenItem(
      number: number, title: "issue \(number)", updatedAt: Date(timeIntervalSince1970: 0),
      author: nil, bodyText: "", assignees: [], labels: [], pullRequest: nil)
  }

  private func issues(_ numbers: Int...) -> [GitHubOpenItem] { numbers.map(issue) }

  private func pullRequest(_ number: Int) -> GitHubOpenItem {
    GitHubOpenItem(
      number: number, title: "pr \(number)", updatedAt: Date(timeIntervalSince1970: 0),
      author: nil, bodyText: "", assignees: [], labels: [],
      pullRequest: .init(
        isDraft: false, review: nil, checks: nil, headRefName: "feat",
        headRepository: nil, baseRefName: "main", additions: 0, deletions: 0))
  }

  private final class PendingFetches {
    var roots: [String: GitHubRepoName] = [:]
    var unavailable: [String: GitHubRepositoryUnavailable] = [:]
    private(set) var fetches: [PendingOpenListFetch] = []
    private(set) var reviewRequests: [(GitHubReviewRequests?) -> Void] = []

    func started(_ kind: GitHubItemKind, _ repo: GitHubRepoName) -> [PendingOpenListFetch] {
      fetches.filter { $0.kind == kind && $0.repo == repo }
    }

    var source: GitHubOpenLists.Source {
      GitHubOpenLists.Source(
        defaultRepository: { root, completion in
          if let reason = self.unavailable[root] { return completion(.failure(reason)) }
          completion(self.roots[root].map { .success($0) } ?? .failure(.notFound))
        },
        openItems: { repo, kind, page, finished in
          self.fetches.append(
            PendingOpenListFetch(repo: repo, kind: kind, page: page, finished: finished))
        },
        reviewRequests: { _, completion in self.reviewRequests.append(completion) })
    }
  }

  private func issueList(_ lists: GitHubOpenLists, _ repo: GitHubRepoName) -> GitHubOpenLists.List?
  {
    lists.repositories[repo]?.issues
  }

  private func lists(_ fetches: PendingFetches, previous: [GitHubOpenItem]? = nil)
    -> GitHubOpenLists
  {
    fetches.roots["/root"] = repo
    var repository = GitHubOpenLists.Repository()
    repository.issues.items = previous
    return GitHubOpenLists(
      repositories: previous == nil ? [:] : [repo: repository], source: fetches.source,
      viewer: GitHubViewer())
  }

  func testOpenResolvesTheRootAndFetchesBothListsKeepingThePreviousOne() {
    let fetches = PendingFetches()
    let lists = lists(fetches, previous: issues(2, 1))

    lists.open(root: "/root")

    XCTAssertEqual(lists.roots["/root"]?.repo, repo)
    XCTAssertEqual(fetches.started(.issue, repo).count, 1)
    XCTAssertEqual(fetches.started(.pr, repo).count, 1)
    XCTAssertEqual(issueList(lists, repo)?.items, issues(2, 1), "ページが届く前は前回の一覧")
    XCTAssertEqual(issueList(lists, repo)?.growing, true)
  }

  func testCompletionReplacesWithTheFetchedListOnly() {
    let fetches = PendingFetches()
    let lists = lists(fetches, previous: issues(5, 4, 3, 2, 1))

    lists.open(root: "/root")
    let fetch = fetches.started(.issue, repo)[0]
    fetch.page(issues(6, 5))
    fetch.page([issue(3)])
    fetch.finished(true)

    XCTAssertEqual(issueList(lists, repo)?.items, issues(6, 5, 3))
    XCTAssertEqual(issueList(lists, repo)?.growing, false)
    XCTAssertEqual(issueList(lists, repo)?.failed, false)
  }

  func testFailureKeepsTheFetchedRangeAndThePreviousRest() {
    let fetches = PendingFetches()
    let lists = lists(fetches, previous: issues(5, 4, 3, 2, 1))

    lists.open(root: "/root")
    let fetch = fetches.started(.issue, repo)[0]
    fetch.page(issues(6, 5, 4))
    fetch.finished(false)

    XCTAssertEqual(issueList(lists, repo)?.items, issues(6, 5, 4, 3, 2, 1))
    XCTAssertEqual(issueList(lists, repo)?.failed, true)
  }

  func testOpenWhileFetchingJoinsAndOpenAfterFinishStartsANewFetch() {
    let fetches = PendingFetches()
    let lists = lists(fetches)

    lists.open(root: "/root")
    fetches.started(.issue, repo)[0].page([issue(3)])
    lists.open(root: "/root")
    XCTAssertEqual(fetches.started(.issue, repo).count, 1, "取得中の 2 本目は撃たない")
    XCTAssertEqual(issueList(lists, repo)?.items, [issue(3)])

    fetches.started(.issue, repo)[0].page([issue(2)])
    fetches.started(.issue, repo)[0].finished(true)
    XCTAssertEqual(issueList(lists, repo)?.items, issues(3, 2), "合流後のページも同じ一覧に入る")

    lists.open(root: "/root")
    XCTAssertEqual(fetches.started(.issue, repo).count, 2, "取り終えた後の取り直しは新しく撃つ")
  }

  func testRefreshIsScopedToRepositoryAndKind() {
    let fetches = PendingFetches()
    let lists = lists(fetches)
    fetches.roots["/other"] = other

    lists.open(root: "/root")
    lists.open(root: "/other")
    XCTAssertEqual(fetches.started(.issue, other).count, 1, "別リポジトリの取得は合流しない")

    fetches.started(.pr, repo)[0].page([pullRequest(9)])
    fetches.started(.pr, repo)[0].finished(true)
    fetches.started(.issue, other)[0].page([issue(1)])
    fetches.started(.issue, other)[0].finished(true)
    XCTAssertEqual(lists.repositories[repo]?.pullRequests.items, [pullRequest(9)])
    XCTAssertNil(issueList(lists, repo)?.items, "PR や別リポジトリの着地は、この issue を巻き込まない")
    XCTAssertEqual(issueList(lists, other)?.items, [issue(1)])
  }

  func testTheSameNumberArrivingTwiceKeepsTheFirst() {
    let fetches = PendingFetches()
    let lists = lists(fetches)
    lists.open(root: "/root")
    let fetch = fetches.started(.issue, repo)[0]

    fetch.page([issue(3)])
    fetch.page([
      GitHubOpenItem(
        number: 3, title: "moved", updatedAt: Date(timeIntervalSince1970: 0), author: nil,
        bodyText: "", assignees: [], labels: [], pullRequest: nil),
      issue(2),
    ])
    fetch.finished(true)

    XCTAssertEqual(issueList(lists, repo)?.items, issues(3, 2))
  }

  func testUnresolvableRootKeepsTheReasonAndTheLastRepository() {
    let fetches = PendingFetches()
    let lists = lists(fetches)
    lists.open(root: "/root")

    fetches.unavailable["/root"] = .ghUnauthed
    lists.open(root: "/root")

    XCTAssertEqual(lists.roots["/root"]?.resolution, .unavailable(.ghUnauthed))
    XCTAssertEqual(lists.roots["/root"]?.repo, repo, "先描きに使う前回のリポジトリ")
  }

  func testRootResolvingToAnotherRepositorySwitchesToItsLists() {
    let fetches = PendingFetches()
    let lists = lists(fetches)
    lists.open(root: "/root")

    fetches.roots["/root"] = other
    lists.open(root: "/root")

    XCTAssertEqual(lists.roots["/root"]?.repo, other)
    XCTAssertEqual(fetches.started(.issue, other).count, 1)
  }

  func testReviewRequestsRecordTheLoginAndTheRequestedNumbers() throws {
    let fetches = PendingFetches()
    let viewer = GitHubViewer()
    fetches.roots["/root"] = repo
    let lists = GitHubOpenLists(source: fetches.source, viewer: viewer)
    lists.open(root: "/root")

    try XCTUnwrap(fetches.reviewRequests.first)(GitHubReviewRequests(login: "me", numbers: [7]))
    XCTAssertEqual(viewer.login, "me")
    XCTAssertEqual(lists.repositories[repo]?.reviewRequests, [7])

    lists.open(root: "/root")
    try XCTUnwrap(fetches.reviewRequests.last)(nil)
    XCTAssertEqual(lists.repositories[repo]?.reviewRequests, [7], "失敗は前回の答えを残す")
  }

  func testMergeBoundaryFollowsThePreviousOrderNotNumbers() {
    XCTAssertEqual(
      GitHubOpenLists.merge(fresh: issues(11, 10, 3), previous: issues(10, 3, 9, 8)),
      issues(11, 10, 3, 9, 8))
  }

  func testMergeWithoutOverlapKeepsTheWholePreviousList() {
    XCTAssertEqual(
      GitHubOpenLists.merge(fresh: issues(7, 6), previous: issues(3, 2)), issues(7, 6, 3, 2))
    XCTAssertEqual(GitHubOpenLists.merge(fresh: [], previous: issues(3, 2)), issues(3, 2))
  }
}

private struct PendingOpenListFetch {
  let repo: GitHubRepoName
  let kind: GitHubItemKind
  let page: ([GitHubOpenItem]) -> Void
  let finished: (Bool) -> Void
}
