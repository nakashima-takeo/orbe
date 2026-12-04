import Foundation

@testable import Orbe

/// タスク画面の fixture（見本 List.png と同じ行・値）。今日は 2025-10-04 に固定し、待ちの日数と期限の曜日を
/// 決定論にする（作成日と期限は見本の今日からの日数の差をそのまま写す）。
extension DesignSceneFixtures {
  static let taskCalendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
    return calendar
  }()

  static var taskToday: Date {
    taskCalendar.date(from: DateComponents(year: 2025, month: 10, day: 4, hour: 10))!
  }

  /// 開いたのは orbe。末尾が Home（受信の提案をタスクにすると付く）。
  static let taskWorkspaces: TaskPaletteWorkspaces = {
    let ids = (0..<3).map { _ in UUID() }
    let all = zip(ids, ["orbe", "work", "Home"]).map {
      TaskPaletteWorkspaces.Entry(id: $0, name: $1)
    }
    return TaskPaletteWorkspaces(opened: all[0], all: all, home: all[2].id)
  }()

  /// 見本の 3 つの後に 33 個を足した 36 個（workspace のメニューがカードに収まらない数）。
  static let taskManyWorkspaces: TaskPaletteWorkspaces = {
    let all =
      taskWorkspaces.all
      + (1...33).map { TaskPaletteWorkspaces.Entry(id: UUID(), name: "client-\($0)") }
    return TaskPaletteWorkspaces(
      opened: taskWorkspaces.opened, all: all, home: taskWorkspaces.home)
  }()

  /// 見本の 7 件（未着手 4・進行中 1・待ち 2）と完了 3 件。ID は作成の順。
  static func taskDesignFile() -> TasksFile {
    let ws = taskWorkspaces.all.map(\.id)
    let daysAgo = { (days: Int) in
      taskCalendar.date(byAdding: .day, value: -days, to: taskToday)!
    }
    func task(
      _ id: Int, _ title: String, _ status: TaskItem.Status = .todo, created: Int,
      waiting: (String, Int)? = nil, priority: TaskItem.Priority = .medium,
      due: String? = nil, workspace: UUID? = nil, description: String = "", by: String? = nil,
      links: [TaskLink] = [], worktree: String? = nil
    ) -> TaskItem {
      TaskItem(
        id: id, title: title, status: status,
        wait: waiting.map { .waiting(TaskItem.Waiting(reason: $0.0, since: daysAgo($0.1))) },
        priority: priority, due: due.flatMap(TaskItem.DueDate.init), workspace: workspace,
        description: description, createdAt: daysAgo(created), createdBy: by, links: links,
        worktree: worktree.map(taskWorktree))
    }
    let tasks = [
      task(
        1, "経費精算を出す", created: 10, priority: .low, due: "2025-10-25", workspace: ws[1],
        description: "交通費 3 件\n  会議室代は別に申請する\n"),
      task(2, "ヘルプの検索を速くする", created: 7, workspace: ws[0]),
      task(
        3, "見積もりの数字を経理に確認する", .inProgress, created: 5, waiting: ("経理の返事", 1),
        workspace: ws[1]),
      task(
        4, "タスク機能の設計", .inProgress, created: 4, workspace: ws[0],
        description: "人と agent が同じ一覧を見て動けるようにする。結び付き・worktree の起動までを"
          + "一続きにし、agent には制御 API と MCP から同じ操作を渡す。",
        links: [taskLink(.issue, "orbe", 212), taskLink(.pr, "orbe", 213)], worktree: "issue-212"),
      task(
        5, "Dispatch: fetch 待ちの間 Esc が効かない", created: 2, priority: .high, workspace: ws[0],
        links: [taskLink(.issue, "orbe", 218)]),
      task(6, "デザインレビューの返事を待つ", created: 1, waiting: ("先方の確認", 0), workspace: ws[0]),
      task(7, "先月の請求書を送る", created: 0, due: "2025-10-09", workspace: ws[0]),
      task(8, "ヘルプに ⌘⇧X を載せる", .done, created: 14, workspace: ws[0], by: "claude"),
      task(9, "請求書のひな形を作る", .done, created: 13),
      task(10, "ブランチ名の検証を直す", .done, created: 12, workspace: ws[0]),
    ]
    return TasksFile(version: TaskPersistence.version, nextId: 11, tasks: tasks)
  }

  /// 見本の一覧のうち、経費精算（ID 1）とヘルプの検索（ID 2）を去年に作り、期限を来年にしたもの（年の付いた作成と
  /// 期限。期限は曜日まで含めて最も長い書式の 12 月 30 日（水））。
  static func taskYearDatesFile() -> TasksFile {
    var file = taskDesignFile()
    let lastYear = { (month: Int, day: Int) in
      taskCalendar.date(from: DateComponents(year: 2024, month: month, day: day, hour: 10))!
    }
    let changes: [Int: (Date, String)] = [
      1: (lastYear(12, 28), "2026-12-30"), 2: (lastYear(11, 15), "2026-01-05"),
    ]
    file.tasks = file.tasks.map { task in
      guard let (createdAt, due) = changes[task.id] else { return task }
      return TaskItem(
        id: task.id, title: task.title, status: task.status, wait: task.wait,
        priority: task.priority, due: TaskItem.DueDate(due), workspace: task.workspace,
        description: task.description, createdAt: createdAt, createdBy: task.createdBy,
        links: task.links, worktree: task.worktree)
    }
    return file
  }

  /// 見本の worktree（`~/wt/<name>`。ファイルシステムには無い）。
  static func taskWorktree(_ name: String) -> TaskWorktree {
    TaskWorktree(key: "\(NSHomeDirectory())/wt/\(name)")
  }

  /// 見本の agent（#212 の worktree で claude が 12 分作業中、#209 の worktree で入力待ち）。
  static func taskAgents() -> WorktreeAgentActivity {
    let agent = { (name: String, state: AgentStateIcon.Kind, minutes: Double) in
      WorktreeAgentActivity.Agent(
        name: "claude", state: state, since: Date().addingTimeInterval(-minutes * 60),
        tabId: 1, tabTitle: name, branch: nil,
        defaultBranch: nil)
    }
    return WorktreeAgentActivity(agents: [
      taskWorktree("issue-212").path: agent("issue-212", .working, 12),
      taskWorktree("pr-209").path: agent("pr-209", .waiting, 3),
    ])
  }

  static func taskLink(_ kind: GitHubItemKind, _ repo: String, _ number: Int) -> TaskLink {
    TaskLink(item: GitHubItemID(repo: "nakatake/\(repo)", number: number)!, kind: kind)
  }

  /// 見本の GitHub の値を詰めた置き場（取得は何もしない）。自分は nakatake で、#88 だけが他人の PR。
  static func taskGitHubItems() -> GitHubItemCache {
    func pr(
      _ title: String, review: GitHubItemSummary.ReviewDecision? = .reviewRequired,
      author: String = "nakatake"
    ) -> GitHubItemAnswer {
      .found(
        GitHubItemSummary(
          title: title, state: .open,
          pullRequest: .init(isDraft: false, review: review, checks: .success, author: author)))
    }
    func issue(_ title: String) -> GitHubItemAnswer {
      .found(GitHubItemSummary(title: title, state: .open, pullRequest: nil))
    }
    let answers: [(TaskLink, GitHubItemAnswer)] = [
      (taskLink(.issue, "orbe", 212), issue("タスク機能の設計")),
      (taskLink(.pr, "orbe", 213), pr("タスク一覧の土台")),
      (taskLink(.pr, "orbe", 209), pr("worktree の掃除を速くする", review: .changesRequested)),
      (taskLink(.pr, "orbe", 214), pr("設定の検索を速くする")),
      (taskLink(.issue, "web-app", 47), issue("ログイン直後に白画面になる")),
      (taskLink(.pr, "orbe", 88), pr("キャッシュ層を差し替える", author: "sato")),
      (taskLink(.issue, "orbe", 218), issue("Dispatch: fetch 待ちの間 Esc が効かない")),
    ]
    return GitHubItemCache(
      answers: Dictionary(uniqueKeysWithValues: answers.map { ($0.0.item, $0.1) }),
      viewer: GitHubViewer(login: "nakatake"), fetch: { _, _ in })
  }

  /// 見本の root（`nakatake/orbe` に解決済み）。
  static let taskRoot = "/work/orbe"
  static let taskRepo = GitHubRepoName(nameWithOwner: "nakatake/orbe")

  /// 見本 XTGitHub1.png・XTGitHub2.png の open 一覧を詰めた置き場（取得は何もしない）。Issue 24 件（自分の
  /// 担当は #212・#218）・PR 7 件（自分の作成は #213・#214・#229、自分へのレビュー依頼は個人宛の #88 と
  /// チーム宛の #231・#233）。
  static func taskOpenLists(viewer: GitHubViewer) -> GitHubOpenLists {
    let hour = { (hours: Double) in taskToday.addingTimeInterval(-hours * 3600) }
    func issue(_ number: Int, _ title: String, _ hours: Double, assignees: [String] = [])
      -> GitHubOpenItem
    {
      GitHubOpenItem(
        number: number, title: title, updatedAt: hour(hours), author: "tanaka",
        bodyText: "", assignees: assignees, labels: [], pullRequest: nil)
    }
    func pr(
      _ number: Int, _ title: String, _ hours: Double, author: String = "nakatake",
      reviewers: [String] = [], teams: [String] = []
    ) -> GitHubOpenItem {
      GitHubOpenItem(
        number: number, title: title, updatedAt: hour(hours), author: author, bodyText: "",
        assignees: [], labels: [],
        pullRequest: .init(
          isDraft: false, review: .reviewRequired, checks: .success, reviewers: reviewers,
          teams: teams, headRefName: "feat", headRepository: nil, baseRefName: "main", additions: 0,
          deletions: 0))
    }
    let fillers = [
      "ヘルプの検索が遅い", "サイドバーの並びを覚える", "テーマの切り替えでちらつく", "通知の音量を変えたい",
      "workspace の改名で色が戻る", "タブの複製でスクロールが消える", "設定の書き出しに対応する",
      "ログの保存先を選べるようにする", "IME の候補窓がずれる", "フォントの太さが反映されない",
      "起動時に前回の窓の大きさへ戻す", "agent の終了を通知する", "コピー時に末尾の空白を落とす",
      "検索の結果に件数を出す", "分割の比率を覚える", "リンクのクリックで開くアプリを選ぶ",
      "選択範囲を共有できるようにする", "最近閉じたタブを戻す", "メニューバーの表示を切り替える",
      "ダークモードの境界線が見えにくい",
    ]
    let issues =
      [
        issue(212, "タスク機能の設計", 30, assignees: ["nakatake"]),
        issue(218, "Dispatch: fetch 待ちの間 Esc が効かない", 50, assignees: ["nakatake"]),
        issue(221, "fetch 中に進捗が出ない", 2),
        issue(220, "Settings: フォント幅の候補が狭い", 20, assignees: ["tanaka"]),
      ]
      + fillers.enumerated().map {
        issue(200 - $0.offset, $0.element, 24 + Double($0.offset) * 12, assignees: ["sato"])
      }
    let pullRequests = [
      pr(213, "タスク一覧の土台", 3),
      pr(214, "設定の検索を速くする", 26),
      pr(88, "キャッシュ層を差し替える", 40, author: "sato", reviewers: ["nakatake"]),
      pr(231, "ログ出力を整理する", 5, author: "tanaka", teams: ["orbe/core"]),
      pr(233, "クラッシュレポートの送信先を変える", 8, author: "tanaka", teams: ["orbe/core"]),
      pr(230, "docs: README を英訳する", 30, author: "sato"),
      pr(229, "ベースの既定を覚える", 70),
    ]
    var repository = GitHubOpenLists.Repository()
    repository.issues.items = issues
    repository.pullRequests.items = pullRequests
    repository.reviewRequests = [88, 231, 233]
    return GitHubOpenLists(
      roots: [taskRoot: .init(resolution: .resolved, repo: taskRepo)],
      repositories: [taskRepo: repository], source: .idle, viewer: viewer)
  }

  static func taskPaletteModel(
    _ file: TasksFile? = nil, openLists: ((GitHubViewer) -> GitHubOpenLists)? = nil,
    sessionTabs: AgentSessionTabs = AgentSessionTabs(), automations: [AutomationSample]? = nil,
    workspaces: TaskPaletteWorkspaces? = nil
  ) -> TaskPaletteModel {
    let items = taskGitHubItems()
    return TaskPaletteModel(
      store: TaskStore(file: file ?? taskDesignFile()), githubItems: items, viewer: items.viewer,
      openLists: (openLists ?? taskOpenLists)(items.viewer), root: taskRoot,
      agents: taskAgents(), sessionTabs: sessionTabs,
      automations: automationRunner(automations ?? automationDesignSamples()),
      workspaces: { workspaces ?? taskWorkspaces }, now: taskToday, timeZone: taskCalendar.timeZone,
      clock: { _ in taskToday })
  }

  /// 見本 SlWait.png・SlResolved.png の待ちの条件。claude が 2 日前に付け、10 分ごとに
  /// 確かめて 17 回失敗している（最後は 3 分前）。時刻はすべて見本の今（`taskToday`。画面の時計も同じ）から数え、期限は
  /// 見本どおり 10/6（月）9:00（`deadline` で替えられる）。
  static func taskWaitCondition(deadline: Date? = nil) -> WaitCondition {
    let now = taskToday
    var condition = WaitCondition(
      WaitConditionRequest(
        description: "PR #214 にレビューが付いたら",
        command:
          "gh pr view 214 --json reviews --jq '.reviews[-1] | [.author.login, .state] | join(\" · \")'",
        everyMinutes: 10,
        deadline: deadline
          ?? taskCalendar.date(
            bySettingHour: 9, minute: 0, second: 0,
            of: taskCalendar.date(byAdding: .day, value: 2, to: now)!)!,
        directory: "\(NSHomeDirectory())/wt/pr-214",
        conversation: WaitConversation(
          command: "claude", sessionId: taskConversationId, workspace: nil)
      ),
      setAt: taskCalendar.date(byAdding: .day, value: -2, to: now)!)
    for minutes in stride(from: 163, through: 3, by: -10) {
      let at = now.addingTimeInterval(-Double(minutes) * 60)
      condition.record(
        WaitCheck(
          startedAt: at, endedAt: at.addingTimeInterval(2), result: .exited(1),
          stderr: minutes == 163 ? "gh: Not Found (HTTP 404)" : ""))
    }
    return condition
  }

  static let taskConversationId = "5f0c2a6e-214"

  /// 見積もりのタスク（ID 3）の待ちに条件を付けた一覧（`how` を渡すと、その解け方で解けた後。期限が来たのは 2 時間前とする）。
  static func taskWaitConditionFile(resolved how: WaitResolution.How? = nil, deadline: Date? = nil)
    -> TasksFile
  {
    var file = taskDesignFile()
    let index = file.tasks.firstIndex { $0.id == 3 }!
    var waiting = file.tasks[index].waiting!
    waiting.condition = taskWaitCondition(deadline: deadline)
    if let how {
      var condition = waiting.condition!
      let at = taskToday.addingTimeInterval(-2 * 60)
      condition.record(WaitCheck(startedAt: at, endedAt: at, result: .success))
      waiting.condition = condition
      file.tasks[index].wait = .resolved(
        WaitResolution(
          waiting: waiting, how: how,
          at: how == .expired ? taskToday.addingTimeInterval(-2 * 3600) : at))
    } else {
      file.tasks[index].wait = .waiting(waiting)
    }
    return file
  }

  /// 見本の解けた後の確認の出力。
  static let taskWaitOutput = "レビューが付いた\n@sato · CHANGES_REQUESTED · コメント 2\n"

  /// 条件を付けた claude の会話のタブ（pr-214）。
  static func taskSessionTabs() -> AgentSessionTabs {
    AgentSessionTabs(tabs: [taskConversationId: .init(tabId: 5, title: "pr-214")])
  }
}
