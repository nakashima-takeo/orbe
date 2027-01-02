import Foundation

enum WorktreePaletteSource: Equatable {
  case loading
  case directory(String)
  case repository(WorktreePaletteRepository)
  case failed(GitFailure)

  var repository: WorktreePaletteRepository? {
    if case .repository(let repository) = self { return repository }
    return nil
  }

  var failure: GitFailure? {
    if case .failed(let failure) = self { return failure }
    return nil
  }
}

struct WorktreePaletteRepository: Equatable {
  let name: String
  let branches: WorktreeBranchList
  let baseFacts: WorktreeBaseFacts
  let baseCandidates: [WorktreeBaseCandidate]
  let defaultBranch: String
  let planner: WorktreeBranchPlanner
  var gitHub = WorktreePaletteGitHub()

  var rules: WorktreeNewBranchRules { planner.newBranchRules }

  var mainIsOnDefaultBranch: Bool {
    guard let branch = branches.main?.branch else { return false }
    return branch == GitRemoteBranchRef.originLocalName(defaultBranch)
  }

  func hasSameGitFacts(as other: Self) -> Bool {
    var copy = self
    copy.gitHub = other.gitHub
    return copy == other
  }
}

struct WorktreePaletteItem: Identifiable, Equatable {
  enum Kind: Equatable {
    case directory(String)
    case main(WorktreeBranchMain)
    case quickCreate(name: String)
    case create(name: String)
    case branch(WorktreeBranchItem)
    case issue(GitHubOpenItem)
    case pullRequest(GitHubOpenItem, plan: WorktreeBranchPlan)
  }

  let kind: Kind

  var action: WorktreePaletteAction {
    switch kind {
    case .directory(let path): .open(.directory(path: path))
    case .main(let main): .open(.directory(path: main.path))
    case .quickCreate(let name), .create(let name): .createBranch(name: name)
    case .branch(let item): .open(item.destination)
    case .issue(let item): .startItem(kind: .issue, number: item.number)
    case .pullRequest(let item, _): .startItem(kind: .pr, number: item.number)
    }
  }

  var id: String {
    switch kind {
    case .directory: "directory"
    case .main: "main"
    case .quickCreate: "quickCreate"
    case .create: "create"
    case .branch(let item): "branch:\(item.name)|\(item.path ?? "")"
    case .issue(let item): "issue:\(item.number)"
    case .pullRequest(let item, _): "pr:\(item.number)"
    }
  }

  var isCreate: Bool {
    switch kind {
    case .quickCreate, .create: true
    case .directory, .main, .branch, .issue, .pullRequest: false
    }
  }

  var gitHubItem: GitHubOpenItem? {
    switch kind {
    case .issue(let item), .pullRequest(let item, _): item
    case .directory, .main, .quickCreate, .create, .branch: nil
    }
  }

  var isBranchRow: Bool {
    switch kind {
    case .main, .branch: true
    case .directory, .quickCreate, .create, .issue, .pullRequest: false
    }
  }
}

struct WorktreePaletteSection: Identifiable, Equatable {
  enum Title: Equatable {
    case newBranch
    case branches(repository: String)
    case issues, pullRequests
  }

  let title: Title?
  let items: [WorktreePaletteItem]

  var id: String {
    switch title {
    case .newBranch: "newBranch"
    case .branches: "branches"
    case .issues: "issues"
    case .pullRequests: "pullRequests"
    case nil: "untitled"
    }
  }
}

enum WorktreePaletteListBuilder {
  struct Input {
    var source: WorktreePaletteSource
    var category: WorktreePaletteCategory = .all
    var query = ""
    var queryKind: WorktreeQueryKind?
    var gitAnswer: (name: String, isValid: Bool)?
    var provisionalName: String?
    var mainAliases: [String] = []
    var issueFilters: Set<GitHubItemFilter> = []
    var pullRequestFilters: Set<GitHubItemFilter> = []
  }

  struct Output: Equatable {
    var sections: [WorktreePaletteSection] = []
    var summary = Summary()
  }

  struct Summary: Equatable {
    var branchCount: Int?
    var issueCount: Int?
    var pullRequestCount: Int?
    var chipBar: WorktreePaletteChipBar?
    var gitHubNote: WorktreePaletteGitHubNote?
    var crossCategoryCount: Int?

    var allCount: Int? {
      branchCount.map { $0 + (issueCount ?? 0) + (pullRequestCount ?? 0) }
    }
  }

  static func build(_ input: Input) -> Output {
    switch input.source {
    case .loading, .failed:
      return Output()
    case .directory(let path):
      return Output(sections: [
        WorktreePaletteSection(title: nil, items: [WorktreePaletteItem(kind: .directory(path))])
      ])
    case .repository(let repository):
      return build(repository, input)
    }
  }

  private static func build(_ repository: WorktreePaletteRepository, _ input: Input) -> Output {
    let query = input.query.trimmingCharacters(in: .whitespacesAndNewlines)
    let gitHub = repository.gitHub
    let branches = repository.branches.overlaying(gitHub.branchPullRequests)
    let main = branches.main.flatMap { main in
      matches(query, mainFields(main, aliases: input.mainAliases)) ? main : nil
    }
    let items = branches.items.filter { matches(query, fields($0)) }
    let issues = gitHub.issues.items?.filter { matches(query, issueFields($0)) }
    let pullRequests = gitHub.pullRequests.items?.filter {
      matches(query, pullRequestFields($0))
    }
    var output = Output(
      summary: Summary(
        branchCount: (main == nil ? 0 : 1) + items.count, issueCount: issues?.count,
        pullRequestCount: pullRequests?.count))
    if input.category != .clean, let kind = input.queryKind,
      let name = createName(query, kind: kind, rules: repository.rules, gitAnswer: input.gitAnswer)
    {
      output.sections.append(
        WorktreePaletteSection(
          title: .newBranch, items: [WorktreePaletteItem(kind: .create(name: name))]))
    }
    var existing = 0
    switch input.category {
    case .all, .branches:
      var head: [WorktreePaletteItem] = []
      if let main { head.append(WorktreePaletteItem(kind: .main(main))) }
      if query.isEmpty, let name = input.provisionalName {
        head.append(WorktreePaletteItem(kind: .quickCreate(name: name)))
      }
      if !head.isEmpty { output.sections.append(WorktreePaletteSection(title: nil, items: head)) }
      if !items.isEmpty {
        output.sections.append(
          WorktreePaletteSection(
            title: input.category == .all ? .branches(repository: repository.name) : nil,
            items: items.map { WorktreePaletteItem(kind: .branch($0)) }))
      }
      existing = output.summary.branchCount ?? 0
      if input.category == .all {
        append(issues ?? [], .issues, gitHub, to: &output)
        append(pullRequests ?? [], .pullRequests, gitHub, to: &output)
      }
    case .issues:
      existing = list(.issue, issues, input.issueFilters, gitHub, to: &output)
    case .pullRequests:
      existing = list(.pr, pullRequests, input.pullRequestFilters, gitHub, to: &output)
    case .clean:
      return output
    }
    if !query.isEmpty, input.category != .all, existing == 0, let all = output.summary.allCount,
      all > 0
    {
      output.summary.crossCategoryCount = all
    }
    return output
  }

  private static func append(
    _ items: [GitHubOpenItem], _ title: WorktreePaletteSection.Title,
    _ gitHub: WorktreePaletteGitHub,
    to output: inout Output
  ) {
    guard !items.isEmpty else { return }
    output.sections.append(
      WorktreePaletteSection(title: title, items: items.map { row($0, gitHub) }))
  }

  private static func list(
    _ kind: GitHubItemKind, _ matched: [GitHubOpenItem]?, _ filters: Set<GitHubItemFilter>,
    _ gitHub: WorktreePaletteGitHub, to output: inout Output
  ) -> Int {
    let list = gitHub.list(kind)
    let unavailable: GitHubRepositoryUnavailable? = {
      if case .unavailable(let reason) = gitHub.resolution { return reason }
      return nil
    }()
    let filterKinds: [GitHubItemFilter] =
      kind == .issue ? [.assigned, .authored] : [.reviewRequested, .authored, .assigned]
    let chips = filterKinds.map { filter in
      WorktreePaletteChipBar.Chip(
        filter: filter, count: chipCount(filter, matched, gitHub), isOn: filters.contains(filter))
    }
    let status: WorktreePaletteChipBar.Status? =
      list.items != nil && (unavailable != nil || list.failed)
      ? .stale : list.growing || gitHub.resolution == .resolving ? .loading : nil
    output.summary.chipBar = WorktreePaletteChipBar(
      kind: kind, chips: chips, repository: gitHub.repo?.name, status: status)
    guard let matched else {
      if let unavailable {
        output.summary.gitHubNote = .unavailable(unavailable)
      } else if list.failed {
        output.summary.gitHubNote = .failed(kind)
      } else {
        output.summary.gitHubNote = .loading
      }
      return 0
    }
    let shown = matched.filter { item in
      filters.isEmpty
        || filters.contains {
          item.passes($0, login: gitHub.login, reviewRequests: gitHub.reviewRequests)
        }
    }
    if shown.isEmpty {
      if list.items?.isEmpty == true, !list.growing {
        output.summary.gitHubNote = .empty(kind)
      } else if !matched.isEmpty {
        output.summary.gitHubNote = .filteredEmpty(kind)
      }
    } else {
      output.sections.append(
        WorktreePaletteSection(title: nil, items: shown.map { row($0, gitHub) }))
    }
    return shown.count
  }

  private static func chipCount(
    _ filter: GitHubItemFilter, _ matched: [GitHubOpenItem]?, _ gitHub: WorktreePaletteGitHub
  ) -> Int? {
    guard let matched else { return nil }
    switch filter {
    case .assigned, .authored: guard gitHub.login != nil else { return nil }
    case .reviewRequested: guard gitHub.reviewRequests != nil else { return nil }
    }
    return matched.filter {
      $0.passes(filter, login: gitHub.login, reviewRequests: gitHub.reviewRequests)
    }.count
  }

  private static func row(_ item: GitHubOpenItem, _ gitHub: WorktreePaletteGitHub)
    -> WorktreePaletteItem
  {
    guard item.pullRequest != nil else { return WorktreePaletteItem(kind: .issue(item)) }
    return WorktreePaletteItem(
      kind: .pullRequest(item, plan: gitHub.pullRequestPlans[item.number] ?? .pending))
  }

  private static func createName(
    _ name: String, kind: WorktreeQueryKind, rules: WorktreeNewBranchRules,
    gitAnswer: (name: String, isValid: Bool)?
  ) -> String? {
    switch kind {
    case .newBranch(let name): name
    case .undecided(.remoteFetch): name
    case .undecided(.gitAnswer): gitAnswer?.isValid == true && rules.allows(name) ? name : nil
    case .empty, .number, .existing, .uncreatable: nil
    }
  }

  private static func matches(_ query: String, _ fields: [String]) -> Bool {
    query.isEmpty || fields.contains { $0.localizedCaseInsensitiveContains(query) }
  }

  private static func mainFields(_ main: WorktreeBranchMain, aliases: [String]) -> [String] {
    [main.branch, tilde(main.path), main.pullRequest.map { "#\($0.number)" }].compactMap { $0 }
      + aliases
  }

  private static func fields(_ item: WorktreeBranchItem) -> [String] {
    [
      item.name, item.path.map(tilde), item.relativeDate,
      item.pullRequest.map { "#\($0.number)" },
    ].compactMap { $0 }
  }

  private static func issueFields(_ item: GitHubOpenItem) -> [String] {
    ["#\(item.number)", item.title] + item.labels
  }

  private static func pullRequestFields(_ item: GitHubOpenItem) -> [String] {
    ["#\(item.number)", item.title, item.pullRequest?.headRefName, item.author].compactMap { $0 }
  }

  private static func tilde(_ path: String) -> String {
    (path as NSString).abbreviatingWithTildeInPath
  }
}
