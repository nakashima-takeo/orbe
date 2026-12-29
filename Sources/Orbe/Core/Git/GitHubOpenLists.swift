import Foundation
import Observation

@Observable final class GitHubOpenLists {
  static let shared = GitHubOpenLists(source: .gh(.shared), viewer: .shared)

  struct Source {
    var defaultRepository:
      (
        _ root: String,
        _ completion: @escaping (Result<GitHubRepoName, GitHubRepositoryUnavailable>) -> Void
      ) -> Void
    var openItems:
      (
        _ repo: GitHubRepoName, _ kind: GitHubItemKind,
        _ page: @escaping ([GitHubOpenItem]) -> Void, _ finished: @escaping (Bool) -> Void
      ) -> Void
    var reviewRequests:
      (_ repo: GitHubRepoName, _ completion: @escaping (GitHubReviewRequests?) -> Void) -> Void

    static func gh(_ cli: GitHubCLI) -> Source {
      Source(
        defaultRepository: { cli.defaultRepository(root: $0, completion: $1) },
        openItems: { repo, kind, page, finished in
          switch kind {
          case .issue: cli.openIssues(repo: repo, page: page, finished: finished)
          case .pr: cli.openPullRequests(repo: repo, page: page, finished: finished)
          }
        },
        reviewRequests: { cli.reviewRequests(repo: $0, completion: $1) })
    }
  }

  enum Resolution: Equatable {
    case resolving
    case unavailable(GitHubRepositoryUnavailable)
    case resolved
  }

  struct Root: Equatable {
    var resolution: Resolution
    var repo: GitHubRepoName?
  }

  struct List: Equatable {
    var items: [GitHubOpenItem]?
    var growing = false
    var failed = false
  }

  struct Repository: Equatable {
    var issues = List()
    var pullRequests = List()
    var reviewRequests: Set<Int>?

    func list(_ kind: GitHubItemKind) -> List { kind == .issue ? issues : pullRequests }
  }

  private(set) var roots: [String: Root]
  private(set) var repositories: [GitHubRepoName: Repository]
  @ObservationIgnored private var refreshes: [RefreshKey: Refresh] = [:]
  @ObservationIgnored private var resolvingRoots: Set<String> = []
  @ObservationIgnored private var requestingReviews: Set<GitHubRepoName> = []
  @ObservationIgnored private let source: Source
  @ObservationIgnored private let viewer: GitHubViewer

  private struct RefreshKey: Hashable {
    let repo: GitHubRepoName
    let kind: GitHubItemKind
  }

  private struct Refresh {
    let previous: [GitHubOpenItem]?
    var fresh: [GitHubOpenItem] = []
  }

  init(
    roots: [String: Root] = [:], repositories: [GitHubRepoName: Repository] = [:],
    source: Source, viewer: GitHubViewer
  ) {
    self.roots = roots
    self.repositories = repositories
    self.source = source
    self.viewer = viewer
  }

  func open(root: String) {
    guard resolvingRoots.insert(root).inserted else { return }
    roots[root, default: Root(resolution: .resolving)].resolution = .resolving
    source.defaultRepository(root) { result in
      self.resolvingRoots.remove(root)
      switch result {
      case .success(let repo):
        self.roots[root] = Root(resolution: .resolved, repo: repo)
        self.refresh(repo, .issue)
        self.refresh(repo, .pr)
        self.refreshReviewRequests(repo)
      case .failure(let reason):
        self.roots[root, default: Root(resolution: .resolving)].resolution = .unavailable(reason)
      }
    }
  }

  private func refresh(_ repo: GitHubRepoName, _ kind: GitHubItemKind) {
    let key = RefreshKey(repo: repo, kind: kind)
    guard refreshes[key] == nil else { return }
    refreshes[key] = Refresh(previous: repositories[repo]?.list(kind).items)
    update(repo, kind) {
      $0.growing = true
      $0.failed = false
    }
    source.openItems(
      repo, kind,
      { nodes in
        guard var refresh = self.refreshes[key] else { return }
        var seen = Set(refresh.fresh.map(\.number))
        refresh.fresh += nodes.filter { seen.insert($0.number).inserted }
        self.refreshes[key] = refresh
        self.update(repo, kind) {
          $0.items = Self.merge(fresh: refresh.fresh, previous: refresh.previous)
        }
      },
      { succeeded in
        guard let refresh = self.refreshes[key] else { return }
        self.refreshes[key] = nil
        self.update(repo, kind) {
          if succeeded { $0.items = refresh.fresh }
          $0.growing = false
          $0.failed = !succeeded
        }
      })
  }

  private func refreshReviewRequests(_ repo: GitHubRepoName) {
    guard requestingReviews.insert(repo).inserted else { return }
    source.reviewRequests(repo) { result in
      self.requestingReviews.remove(repo)
      guard let result else { return }
      self.viewer.record(result.login)
      self.repositories[repo, default: Repository()].reviewRequests = result.numbers
    }
  }

  private func update(
    _ repo: GitHubRepoName, _ kind: GitHubItemKind, _ change: (inout List) -> Void
  ) {
    switch kind {
    case .issue: change(&repositories[repo, default: Repository()].issues)
    case .pr: change(&repositories[repo, default: Repository()].pullRequests)
    }
  }

  static func merge(fresh: [GitHubOpenItem], previous: [GitHubOpenItem]?) -> [GitHubOpenItem] {
    guard let previous else { return fresh }
    let numbers = Set(fresh.map(\.number))
    let rest = previous.lastIndex { numbers.contains($0.number) }.map { $0 + 1 } ?? 0
    return fresh + previous[rest...]
  }
}
