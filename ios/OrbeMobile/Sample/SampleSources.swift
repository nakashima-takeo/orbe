extension SampleData {
  static let worktreeSources = WorktreeSources(
    newBranch: "new",
    groups: [
      .branch: .init(items: branches), .issue: .init(items: issues),
      .pullRequest: .init(items: pullRequests),
    ])

  static let partialSources: WorktreeSources = {
    let message = "gh が認証されていません — gh auth login で認証してください"
    return WorktreeSources(
      newBranch: "new",
      groups: [
        .branch: .init(items: branches), .issue: .init(message: message),
        .pullRequest: .init(message: message),
      ])
  }()

  static let lostInstruction = issue(147, "接続が切れたときに送信中だった指示が、つなぎ直した後に失われる")

  static let docsPullRequest = pullRequest(
    142, "emit API の説明を README と docs に追記する", hasWorktree: true)

  private static let issues = [
    issue(153, "emit API の再送の間隔を、イベントの種類ごとに設定できるようにする"),
    issue(151, "夜間テストが、タイムゾーンの違いで失敗する", hasWorktree: true),
    lostInstruction,
    issue(144, "README の英語版を、日本語版に合わせて更新する"),
    issue(139, "リリース手順から、CI と重複している確認を外す"),
    issue(136, "emit のイベントを、発生元と種類で絞り込めるようにする"),
    issue(131, "設定ファイルを読み込めないときに、行番号と理由を表示する"),
    issue(128, "サーバーを停止しても、ポートが数秒間使用中のままになる"),
    issue(122, "emit_sources に、名前の重複を防ぐ制約を追加する"),
    issue(119, "一覧の読み込みが、イベントの件数に比例して遅くなる"),
  ]

  private static let pullRequests = [
    docsPullRequest,
    pullRequest(140, "Puma を 7 系に更新する"),
  ]

  private static let branches = [
    branch("main", hasWorktree: true), branch("docs/emit-api", hasWorktree: true),
    branch("issue/151", hasWorktree: true), branch("feat/emit-filter"),
    branch("fix/port-in-use"), branch("chore/puma-7"), branch("origin/release/0.8"),
    branch("origin/feat/session-restore"), branch("origin/fix/ime-caret"),
    branch("origin/perf/scroll"),
  ]

  private static func branch(_ name: String, hasWorktree: Bool = false) -> WorktreeSource {
    WorktreeSource(id: "branch:\(name)", kind: .branch, title: name, hasWorktree: hasWorktree)
  }

  private static func issue(
    _ number: Int, _ title: String, hasWorktree: Bool = false
  ) -> WorktreeSource {
    WorktreeSource(
      id: "issue:\(number)", kind: .issue, number: number, title: title, hasWorktree: hasWorktree,
      prompt: "Issue #\(number) に取り掛かってください。内容は gh で読んでください: "
        + "https://github.com/example/orbe-core/issues/\(number)")
  }

  private static func pullRequest(
    _ number: Int, _ title: String, hasWorktree: Bool = false
  ) -> WorktreeSource {
    WorktreeSource(
      id: "pr:\(number)", kind: .pullRequest, number: number, title: title,
      hasWorktree: hasWorktree,
      prompt: "PR #\(number) のブランチです。内容は gh で読んでください: "
        + "https://github.com/example/orbe-core/pull/\(number)")
  }
}
