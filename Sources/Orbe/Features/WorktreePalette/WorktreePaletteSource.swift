import Foundation

/// 一覧の元（一覧を組み立てる材料）。データ供給が組み直しのたびに 1 回だけ代入する。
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

/// リポジトリの 1 回の取得のスナップショット。
struct WorktreePaletteRepository: Equatable {
  /// リポジトリ名（本体のディレクトリ名）。
  let name: String
  let branches: WorktreeBranchList
  /// 作成行の名前と作成先の衝突の規則。
  let rules: WorktreeNewBranchRules
  /// ベースの選択肢の材料。
  let baseFacts: WorktreeBaseFacts
  /// ベースを選ぶ画面の候補（ローカルの後にリモート、それぞれ新しい順）。
  let baseCandidates: [WorktreeBaseCandidate]
  /// 既定ブランチ（`origin/main` か、解決できなければ `main`）。
  let defaultBranch: String

  /// 本体が既定ブランチを checkout している。
  var mainIsOnDefaultBranch: Bool {
    guard let branch = branches.main?.branch else { return false }
    return branch == GitBranch.localName(fromRemote: defaultBranch)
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
  }

  let kind: Kind

  /// 行を決定したときの値。選択の復元（行が差し替わったときに同じ行を探す）のキーを兼ねる。
  var action: WorktreePaletteAction {
    switch kind {
    case .directory(let path): .open(.directory(path: path))
    case .main(let main): .open(.directory(path: main.path))
    case .quickCreate(let name), .create(let name): .createBranch(name: name)
    case .branch(let item): .open(item.destination)
    }
  }

  var id: String {
    switch kind {
    case .directory: "directory"
    case .main: "main"
    case .quickCreate: "quickCreate"
    case .create: "create"
    case .branch(let item): "branch:\(item.name)|\(item.path ?? "")"
    }
  }

  /// 作成・クイック作成の行（ベースを選べる行）。
  var isCreate: Bool {
    switch kind {
    case .quickCreate, .create: true
    case .directory, .main, .branch: false
    }
  }
}

/// 見出しと行のグループ。
struct WorktreePaletteSection: Identifiable, Equatable {
  enum Title: Equatable {
    case newBranch
    /// リポジトリ名を添えた Branches の見出し（カテゴリがすべてのときだけ）。
    case branches(repository: String)
  }

  let title: Title?
  let items: [WorktreePaletteItem]

  var id: String {
    switch title {
    case .newBranch: "newBranch"
    case .branches: "branches"
    case nil: "untitled"
    }
  }
}

/// 表示する行の組み立て（純関数）。絞り込み・作成行とクイック作成行の有無・見出し・左レールの件数を決める。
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
  }

  struct Output: Equatable {
    var sections: [WorktreePaletteSection] = []
    /// 絞り込みで残った本体とブランチ項目の数（左レールのすべて・Branches）。リポジトリでなければ nil。
    var branchCount: Int?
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
    let main = repository.branches.main.flatMap { main in
      matches(query, mainFields(main, aliases: input.mainAliases)) ? main : nil
    }
    let items = repository.branches.items.filter { matches(query, fields($0)) }
    let count = (main == nil ? 0 : 1) + items.count
    var sections: [WorktreePaletteSection] = []
    if input.category != .clean, let kind = input.queryKind,
      let name = createName(query, kind: kind, rules: repository.rules, gitAnswer: input.gitAnswer)
    {
      sections.append(
        WorktreePaletteSection(
          title: .newBranch, items: [WorktreePaletteItem(kind: .create(name: name))]))
    }
    guard input.category == .all || input.category == .branches else {
      return Output(sections: sections, branchCount: count)
    }
    var head: [WorktreePaletteItem] = []
    if let main { head.append(WorktreePaletteItem(kind: .main(main))) }
    if query.isEmpty, let name = input.provisionalName {
      head.append(WorktreePaletteItem(kind: .quickCreate(name: name)))
    }
    if !head.isEmpty { sections.append(WorktreePaletteSection(title: nil, items: head)) }
    if !items.isEmpty {
      sections.append(
        WorktreePaletteSection(
          title: input.category == .all ? .branches(repository: repository.name) : nil,
          items: items.map { WorktreePaletteItem(kind: .branch($0)) }))
    }
    return Output(sections: sections, branchCount: count)
  }

  /// 作成行に出す名前（出さないなら nil）。git の応答を待つ間は、直前の応答が有効で規則が通れば今の入力で
  /// 出す——キー入力のたびに行が消えて再表示されることがないようにする。
  static func createName(
    _ name: String, kind: WorktreeQueryKind, rules: WorktreeNewBranchRules,
    gitAnswer: (name: String, isValid: Bool)?
  ) -> String? {
    switch kind {
    case .newBranch(let name): name
    case .undecided(.remoteFetch): name
    case .undecided(.gitAnswer): gitAnswer?.isValid == true && rules.allows(name) ? name : nil
    case .empty, .number, .existing, .naturalLanguage: nil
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

  private static func tilde(_ path: String) -> String {
    (path as NSString).abbreviatingWithTildeInPath
  }
}

#if DEBUG
  extension WorktreePaletteSource {
    /// 見本の一覧（Claude Design の worktree パレットの見本と同じ行）。
    static var designSample: Self { .repository(.designSample()) }
  }

  extension WorktreePaletteRepository {
    /// 見本のリポジトリ。`edit` で git の列挙の入力（worktree・ローカルとリモートのブランチ・汚れ・タブ・PR）に手を入れて、派生の見本を作れる。
    static func designSample(
      _ edit: (inout WorktreeBranchListBuilder.Input) -> Void = { _ in }
    ) -> Self {
      var input = designSampleInput
      edit(&input)
      let home = NSHomeDirectory()
      return WorktreePaletteRepository(
        name: "orbe", branches: WorktreeBranchListBuilder.build(input),
        rules: WorktreeNewBranchRules(
          localBranches: input.localBranches.map(\.name),
          remoteBranches: input.remoteBranches.map(\.name), remoteBranchesLanded: true,
          worktreePaths: input.worktrees.map(\.path), template: "~/wt/{slug}",
          repoPath: "\(home)/src/orbe"),
        baseFacts: WorktreeBaseFacts(
          previous: "origin/release/0.8", defaultBranch: "origin/main", current: "feat/issue-212"),
        baseCandidates: input.localBranches.map {
          WorktreeBaseCandidate(name: $0.name, relativeDate: $0.relativeDate, isRemote: false)
        }
          + (input.remoteBranches + [
            GitBranch(name: "origin/main", relativeDate: "1h ago", upstream: nil),
            GitBranch(name: "origin/release/0.8", relativeDate: "6d ago", upstream: nil),
          ]).map {
            WorktreeBaseCandidate(name: $0.name, relativeDate: $0.relativeDate, isRemote: true)
          },
        defaultBranch: "origin/main")
    }

    private static var designSampleInput: WorktreeBranchListBuilder.Input {
      let home = NSHomeDirectory()
      return WorktreeBranchListBuilder.Input(
        worktrees: [
          GitWorktree(path: "\(home)/src/orbe", branch: "main", head: "m0", isMain: true),
          GitWorktree(
            path: "\(home)/wt/issue-212", branch: "feat/issue-212", head: "a1", isMain: false),
          GitWorktree(path: "\(home)/wt/pr-214", branch: "fix/tab-plus", head: "b2", isMain: false),
          GitWorktree(
            path: "\(home)/wt/perf-scroll", branch: "perf/scroll", head: "c3", isMain: false),
          GitWorktree(
            path: "\(home)/wt/dispatch-delete", branch: "feat/dispatch-delete", head: "d4",
            isMain: false),
        ],
        localBranches: [
          GitBranch(name: "feat/issue-212", relativeDate: "12m ago", upstream: nil),
          GitBranch(name: "fix/tab-plus", relativeDate: "1h ago", upstream: nil),
          GitBranch(name: "main", relativeDate: "1h ago", upstream: nil),
          GitBranch(
            name: "feat/mcp-automation", relativeDate: "3h ago",
            upstream: upstream("feat/mcp-automation", ahead: 2, behind: 0)),
          GitBranch(name: "perf/scroll", relativeDate: "2d ago", upstream: nil),
          GitBranch(
            name: "fix/ime-caret", relativeDate: "2d ago",
            upstream: upstream("fix/ime-caret", ahead: 0, behind: 3)),
          GitBranch(name: "feat/dispatch-delete", relativeDate: "4d ago", upstream: nil),
        ],
        remoteBranches: [
          GitBranch(
            name: "origin/feat/session-restore", relativeDate: "taro · 5h ago", upstream: nil)
        ],
        remoteFetchLanded: true,
        statuses: [
          "\(home)/src/orbe": GitWorktreeStatusCounts(modified: 0, untracked: 0),
          "\(home)/wt/issue-212": GitWorktreeStatusCounts(modified: 3, untracked: 0),
          "\(home)/wt/pr-214": GitWorktreeStatusCounts(modified: 0, untracked: 0),
          "\(home)/wt/perf-scroll": GitWorktreeStatusCounts(modified: 1, untracked: 1),
          "\(home)/wt/dispatch-delete": GitWorktreeStatusCounts(modified: 0, untracked: 0),
        ],
        tabs: [
          WorktreeTabSnapshot(
            cwd: "\(home)/wt/issue-212", title: "claude", agentState: "working", isActive: true),
          WorktreeTabSnapshot(
            cwd: "\(home)/wt/pr-214", title: "claude", agentState: "waiting", isActive: false),
        ],
        pullRequests: [
          .local("feat/issue-212"): WorktreeBranchPRSummary(number: 216, state: .open),
          .local("fix/tab-plus"): WorktreeBranchPRSummary(number: 214, state: .open),
          .local("feat/dispatch-delete"): WorktreeBranchPRSummary(number: 198, state: .merged),
        ])
    }

    /// origin を追跡する upstream。
    static func upstream(_ name: String, ahead: Int, behind: Int) -> GitUpstream {
      GitUpstream(
        short: "origin/\(name)", ref: "refs/remotes/origin/\(name)", remote: "origin",
        remoteRef: "refs/heads/\(name)", track: .counts(ahead: ahead, behind: behind))
    }
  }
#endif
