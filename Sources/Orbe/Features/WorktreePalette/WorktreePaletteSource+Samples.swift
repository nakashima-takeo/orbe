import Foundation

#if DEBUG
  extension WorktreePaletteSource {
    /// 見本の一覧（Claude Design の worktree パレットの見本と同じ行）。
    static var designSample: Self { .repository(.designSample()) }
  }

  extension WorktreePaletteRepository {
    /// 見本のリポジトリ。`edit` で git の列挙の入力（worktree・ローカルとリモートのブランチ・汚れ・タブ）に手を
    /// 入れて、派生の見本を作れる。GitHub の部分はブランチの行に重ねる PR だけ（Issue・PR の一覧は
    /// `withDesignGitHub()` で足す）。
    static func designSample(
      _ edit: (inout WorktreeBranchListBuilder.Input) -> Void = { _ in }
    ) -> Self {
      var input = designSampleInput
      edit(&input)
      let home = NSHomeDirectory()
      let rules = WorktreeNewBranchRules(
        localBranches: input.localBranches.map(\.name),
        remoteBranches: input.remoteBranches.map(\.name), remoteBranchesLanded: true,
        worktreePaths: input.worktrees.map(\.path), template: "~/wt/{slug}",
        repoPath: "\(home)/src/orbe")
      return WorktreePaletteRepository(
        name: "orbe", branches: WorktreeBranchListBuilder.build(input), rules: rules,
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
        defaultBranch: "origin/main",
        // 見本の PR の head は origin にあるものとして材料に入れる（一覧の行は見本どおりに増やさない）。
        planner: WorktreeBranchPlanner(
          worktrees: input.worktrees, localBranches: input.localBranches,
          remoteBranches: input.remoteBranches
            + ["origin/fix/ime-palette", "origin/refactor/glass-tokens"].map {
              GitBranch(name: $0, relativeDate: "1d ago", upstream: nil)
            },
          remoteFetchLanded: true,
          remoteListing: .read(["origin": "https://github.com/\(designRepo.value).git"]),
          pushDefaultRemote: nil, gitHubState: .ready,
          repositoryNames: [designRepo: .found(designRepo)], newBranchRules: rules),
        gitHub: WorktreePaletteGitHub(branchPullRequests: [
          .local("feat/issue-212"): WorktreeBranchPRSummary(number: 216, state: .open),
          .local("fix/tab-plus"): WorktreeBranchPRSummary(number: 214, state: .open),
          .local("feat/dispatch-delete"): WorktreeBranchPRSummary(number: 198, state: .merged),
          .remote("origin/feat/session-restore"): WorktreeBranchPRSummary(
            number: 218, state: .open),
        ]))
    }

    /// 見本のリポジトリ（GitHub の `orbe-dev/orbe`）。
    static let designRepo = GitHubRepoName(nameWithOwner: "orbe-dev/orbe")

    /// 見本の Issue・PR の一覧を取り終えた GitHub の部分を足したもの（見本の #221 など）。自分は `me`。更新日時は
    /// `now` からの相対で置く。`edit` で一覧に手を入れて、派生の見本を作れる。
    func withDesignGitHub(
      now: Date, _ edit: (inout [GitHubOpenItem], inout [GitHubOpenItem]) -> Void = { _, _ in }
    ) -> Self {
      var issues = Self.designIssues(now: now)
      var pullRequests = Self.designPullRequests(now: now)
      edit(&issues, &pullRequests)
      var repository = self
      repository.gitHub.resolution = .resolved
      repository.gitHub.repo = Self.designRepo
      repository.gitHub.issues = GitHubOpenLists.List(items: issues)
      repository.gitHub.pullRequests = GitHubOpenLists.List(items: pullRequests)
      repository.gitHub.reviewRequests = [218, 211]
      repository.gitHub.login = "me"
      repository.gitHub.pullRequestPlans = WorktreePaletteGitHub.pullRequestPlans(
        pullRequests, in: Self.designRepo, planner: planner)
      return repository
    }

    private static func designIssues(now: Date) -> [GitHubOpenItem] {
      [
        GitHubOpenItem(
          number: 221, title: "タブ行の連内「＋」から agent と shell を直接開けるようにする",
          updatedAt: now.addingTimeInterval(-2 * 3_600), author: "me",
          body: "今の worktree にタブを足したいだけの操作がパレットと混ざっている。アクティブな連の右端に「＋」を置き、"
            + "claude / codex / agy / shell を直接起動できるようにする。",
          assignees: ["me"], labels: ["ux", "chrome"], pullRequest: nil),
        GitHubOpenItem(
          number: 219, title: "パレットから GitHub Issue / PR を直接開きたい",
          updatedAt: now.addingTimeInterval(-26 * 3_600), author: "taro",
          body: "タスク化を経由せず、Issue から新規ブランチ作成・PR から head checkout を 1 画面で完結させたい。"
            + "絞り込みチップと本文プレビューも併設する。",
          assignees: ["me"], labels: ["ux", "palette"], pullRequest: nil),
        GitHubOpenItem(
          number: 207, title: "worktree 作成時に .env や依存セットアップを自動実行したい",
          updatedAt: now.addingTimeInterval(-4 * 86_400), author: "me",
          body: "新しく worktree を切るたびに .env のコピーを手動でやるのが手間。リポジトリ設定で setup / archive "
            + "フックを定義できるようにする案。",
          assignees: [], labels: ["enhancement"], pullRequest: nil),
      ]
    }

    private static func designPullRequests(now: Date) -> [GitHubOpenItem] {
      func hoursAgo(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3_600) }
      return [
        GitHubOpenItem(
          number: 218, title: "feat: session restore after crash", updatedAt: hoursAgo(5),
          author: "taro",
          body: "異常終了後に前回開いていた worktree とエージェントセッションを自動復元する。クラッシュログと復帰時の"
            + "確認バナーも合わせて実装。",
          assignees: [], labels: [],
          pullRequest: .init(
            isDraft: false, review: .reviewRequired, checks: .success, reviewers: ["me"], teams: [],
            headRefName: "feat/session-restore", headRepository: designRepo, baseRefName: "main",
            additions: 312, deletions: 48)),
        GitHubOpenItem(
          number: 215, title: "fix: IME marked text in palette search field",
          updatedAt: hoursAgo(26), author: "me",
          body: "日本語変換の未確定文字が残っている間にプレースホルダが重なる不具合を修正。field editor の markedText "
            + "監視を共通モディファイアへ統合。",
          assignees: ["me"], labels: [],
          pullRequest: .init(
            isDraft: false, review: .approved, checks: .success, reviewers: [], teams: [],
            headRefName: "fix/ime-palette", headRepository: designRepo, baseRefName: "main",
            additions: 44, deletions: 12)),
        GitHubOpenItem(
          number: 211, title: "refactor: unify popup glass tokens across chrome",
          updatedAt: hoursAgo(50), author: "hanako",
          body: "エディター面と chrome 面のポップアップトークンを整理し、スナップショットテストを更新。CI の Light "
            + "テーマ比較で 1 件差分あり。",
          assignees: [], labels: [],
          pullRequest: .init(
            isDraft: false, review: .reviewRequired, checks: .failure, reviewers: [],
            teams: ["orbe-dev/chrome"], headRefName: "refactor/glass-tokens",
            headRepository: designRepo, baseRefName: "main", additions: 89, deletions: 114)),
      ]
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
