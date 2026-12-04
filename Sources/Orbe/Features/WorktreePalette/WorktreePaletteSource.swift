import Foundation

/// 一覧の元（一覧を組み立てる材料）。データ供給が組み直しのたびに 1 回だけ `WorktreePaletteModel.setSource(_:)` で渡す。
enum WorktreePaletteSource: Equatable {
  /// git の列挙がまだ一度も完了していない。
  case loading
  /// git の外のディレクトリ（パス）。
  case directory(String)
  case repository(WorktreePaletteRepository)

  var repository: WorktreePaletteRepository? {
    if case .repository(let repository) = self { return repository }
    return nil
  }
}

/// リポジトリの 1 回の取得のスナップショット。git の部分（git の列挙・作業ツリーの汚れ・タブ・作成行の規則・
/// 決め方の材料）と、GitHub から届く値だけを持つ GitHub の部分（`gitHub`）に分かれる——モデルは、組み直しで
/// git の部分が変わったときだけ選択を入力の規則で選び直す。
struct WorktreePaletteRepository: Equatable {
  /// リポジトリ名（本体のディレクトリ名）。
  let name: String
  /// Branches の一覧（PR は `gitHub.branchPullRequests` を行を組むときに重ねる）。
  let branches: WorktreeBranchList
  /// ベースの選択肢の材料。
  let baseFacts: WorktreeBaseFacts
  /// ベースを選ぶ画面の候補（ローカルの後にリモート、それぞれ新しい順）。
  let baseCandidates: [WorktreeBaseCandidate]
  /// 既定ブランチ（`origin/main` か、解決できなければ `main`）。
  let defaultBranch: String
  /// Issue・PR から手元のブランチを決める材料。
  let planner: WorktreeBranchPlanner
  var gitHub = WorktreePaletteGitHub()

  /// 作成行の名前と作成先の衝突の規則。Issue の用意の仕方と同じ値を読む。
  var rules: WorktreeNewBranchRules { planner.newBranchRules }

  /// 本体が既定ブランチを checkout している。
  var mainIsOnDefaultBranch: Bool {
    guard let branch = branches.main?.branch else { return false }
    return branch == GitBranch.localName(fromRemote: defaultBranch)
  }

  /// git の部分が `other` と同じ（GitHub の部分だけが違うか、まったく同じ）。
  func hasSameGitFacts(as other: Self) -> Bool {
    var copy = self
    copy.gitHub = other.gitHub
    return copy == other
  }
}

/// 一覧の 1 行。
struct WorktreePaletteItem: Identifiable, Equatable {
  enum Kind: Equatable {
    /// git の外の「このディレクトリ」（パス）。
    case directory(String)
    /// 本体。
    case main(WorktreeBranchMain)
    /// 仮の名前で新しいブランチを作り、その worktree で起動する（検索欄が空のとき）。
    case quickCreate(name: String)
    /// 打った名前で新しいブランチを作り、その worktree で起動する。
    case create(name: String)
    case branch(WorktreeBranchItem)
    /// open な Issue。`issue/<番号>` のブランチで始める。
    case issue(GitHubOpenItem)
    /// open な PR。head のブランチで始める。`plan` は一覧の元を組んだ時点の用意の仕方。
    case pullRequest(GitHubOpenItem, plan: WorktreeBranchPlan)
  }

  let kind: Kind

  /// 行を決定したときの値。選択の復元（行が差し替わったときに同じ行を探す）のキーを兼ねる。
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

  /// 作成・クイック作成の行（ベースを選べる行）。
  var isCreate: Bool {
    switch kind {
    case .quickCreate, .create: true
    case .directory, .main, .branch, .issue, .pullRequest: false
    }
  }

  /// Issue か PR の行の項目。
  var gitHubItem: GitHubOpenItem? {
    switch kind {
    case .issue(let item), .pullRequest(let item, _): item
    case .directory, .main, .quickCreate, .create, .branch: nil
    }
  }

  /// 本体かブランチの行。
  var isBranchRow: Bool {
    switch kind {
    case .main, .branch: true
    case .directory, .quickCreate, .create, .issue, .pullRequest: false
    }
  }
}

/// 見出しと行のグループ。
struct WorktreePaletteSection: Identifiable, Equatable {
  enum Title: Equatable {
    case newBranch
    /// リポジトリ名を添えた Branches の見出し（カテゴリがすべてのときだけ）。
    case branches(repository: String)
    /// Issue・PR の見出し（カテゴリがすべてのときだけ）。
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

/// 表示する行の組み立て（純関数）。絞り込み・作成行とクイック作成行の有無・見出し・左レールの件数・チップの並び・
/// GitHub の状態・カテゴリをまたぐ案内を決める。
enum WorktreePaletteListBuilder {
  struct Input {
    var source: WorktreePaletteSource
    var category: WorktreePaletteCategory = .all
    var query = ""
    /// 入力の分類。一覧の元がリポジトリのときだけ値を持つ。
    var queryKind: WorktreeQueryKind?
    /// 入力した名前が有効かどうかについて、最後に返ってきた git の応答。
    var gitAnswer: (name: String, isValid: Bool)?
    /// クイック作成で作る仮の名前。
    var provisionalName: String?
    /// 本体の行に一致させる語（「本体」の各言語の表記）。
    var mainAliases: [String] = []
    /// オンのチップ（Issue 用と PR 用。どれかに当たる項目を出す。空は全件）。
    var issueFilters: Set<GitHubItemFilter> = []
    var pullRequestFilters: Set<GitHubItemFilter> = []
  }

  struct Output: Equatable {
    var sections: [WorktreePaletteSection] = []
    var summary = Summary()
  }

  /// 組み立ての結果のうち、行以外のもの（左レールの件数・チップの並び・GitHub の状態・カテゴリをまたぐ案内）。
  struct Summary: Equatable {
    /// 絞り込みで残った本体とブランチ項目の数（左レールの Branches）。リポジトリでなければ nil。
    var branchCount: Int?
    /// 検索で絞った後（チップで絞る前）の Issue・PR の数。一覧がまだ無ければ nil。
    var issueCount: Int?
    var pullRequestCount: Int?
    /// Issues・PRs のチップの並び。
    var chipBar: WorktreePaletteChipBar?
    /// Issues・PRs の一覧の場所に出す状態。
    var gitHubNote: WorktreePaletteGitHubNote?
    /// 今のカテゴリに一致する既存の行が無く、カテゴリ「すべて」には一致があるときの、「すべて」の件数。
    var crossCategoryCount: Int?

    /// 左レールのすべての件数（Branches・Issues・PRs の和）。
    var allCount: Int? {
      branchCount.map { $0 + (issueCount ?? 0) + (pullRequestCount ?? 0) }
    }
  }

  static func build(_ input: Input) -> Output {
    switch input.source {
    case .loading:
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

  /// カテゴリがすべてのときの Issue・PR の欄。
  private static func append(
    _ items: [GitHubOpenItem], _ title: WorktreePaletteSection.Title,
    _ gitHub: WorktreePaletteGitHub,
    to output: inout Output
  ) {
    guard !items.isEmpty else { return }
    output.sections.append(
      WorktreePaletteSection(title: title, items: items.map { row($0, gitHub) }))
  }

  /// Issues・PRs の一覧（見出しなし）と、そのチップの並びと状態。返すのは出した行の数。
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

  /// 作成行に出す名前（出さないなら nil）。git の応答を待つ間は、直前の応答が有効で規則が通れば今の入力で
  /// 出す——キー入力のたびに行が消えて再表示されることがないようにする。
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

  /// 大文字小文字を区別しない部分一致。空の入力はすべてに一致する。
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

  /// `#` の後が数字だけの入力は `#N` に部分一致するので、`#21` は番号の前方一致になる。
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
