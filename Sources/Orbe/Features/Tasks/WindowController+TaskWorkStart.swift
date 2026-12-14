import Foundation

/// タスクから作業を始める（`start_task`）。タスクの付き先で作業場の用意が分かれ——リポジトリの workspace のタスクは
/// タスクの行き先の規則で worktree（`TaskRepoWorktree`）、Home のタスクは Home の中のタスクごとの
/// フォルダ（`HomeTaskFolder`）——その後は同じ。`TaskStore.begin` でタスクを進行中にして作業場を付け、
/// タスクの workspace に agent のタブを選ばずに起こす。
extension WindowController {
  func controlStartTask(
    _ request: TaskStartRequest, completion: @escaping (Result<Any, ControlError>) -> Void
  ) {
    guard !isTerminatingHarness else {
      return completion(.failure(ControlServer.applicationTerminating))
    }
    guard let task = taskStore.tasks.first(where: { $0.id == request.taskId }) else {
      return completion(.failure(Self.taskNotFound(request.taskId)))
    }
    guard
      let workspace = task.workspace.flatMap({ id in workspaces.first { $0.id == id } }),
      let index = workspaces.firstIndex(where: { $0 === workspace })
    else {
      return completion(
        .failure(
          ControlError(
            code: -32602,
            message: "task \(task.id) has no workspace; attach one with update_task first")))
    }
    let settings = settingsStore.effective(override: workspace.settingsOverride)
    let resolved: ResolvedAgent? =
      if let command = request.agent {
        availableAgents(in: workspace).first(where: { $0.command == command })
      } else {
        resolveDefaultAgent(in: workspace)
      }
    guard let agent = resolved else {
      return completion(
        .failure(
          ControlError(code: -32602, message: "agent not detected: \(request.agent ?? "none")")))
    }
    let begin = { [weak self] (result: Result<TaskWorkplace, TaskStartFailure>, input: String?) in
      guard let self else { return }
      switch result {
      case .failure(let failure):
        completion(.failure(failure.controlError))
      case .success(let workplace):
        completion(
          self.beginTaskWork(
            task.id, in: workspace.id, at: workplace, agent: agent, firstInput: input))
      }
    }
    let prompt = request.prompt.flatMap { $0.isEmpty ? nil : $0 }
    if store.isHome(index) {
      begin(
        prepareHomeTaskFolder(task),
        TaskStartText.homeFirstInput(task, prompt: prompt, l10n: localization))
      return
    }
    let candidates: [String]
    switch repositoryCandidates(task, repo: request.repo, root: workspace.rootPath) {
    case .success(let found): candidates = found
    case .failure(let error): return completion(.failure(error))
    }
    let localization = localization
    let template = settings[SettingKeys.worktreeDir]
    TaskRepoWorktree(
      task: task, branch: request.branch, candidates: candidates, items: .shared,
      makeFacts: {
        WorktreeRepoFacts(cwd: $0, localization: localization, worktreeTemplate: template)
      }
    ).start { begin($0, prompt) }
  }

  /// リポジトリを探す場所（順に試す）。タスクの worktree があればそれ、無ければ `repo`（リポジトリの中の絶対パス）、
  /// 最後に workspace の root。
  private func repositoryCandidates(_ task: TaskItem, repo: String?, root: String) -> Result<
    [String], ControlError
  > {
    if let worktree = task.worktree, worktree.exists { return .success([worktree.path, root]) }
    guard let repo else { return .success([root]) }
    var isDirectory: ObjCBool = false
    guard repo.hasPrefix("/"),
      FileManager.default.fileExists(atPath: repo, isDirectory: &isDirectory),
      isDirectory.boolValue
    else {
      return .failure(
        ControlError(code: -32602, message: "repo is not an absolute path to a directory: \(repo)"))
    }
    return .success([repo, root])
  }

  /// Home のタスクの作業場を用意する（無ければ作る）。Home が git の中にあると作業場の一致が崩れるので拒む。
  private func prepareHomeTaskFolder(_ task: TaskItem) -> Result<TaskWorkplace, TaskStartFailure> {
    let home = HomeFolder.url.path
    guard !HomeTaskFolder.isInsideGit(home: home) else {
      return .failure(.failed("Home is inside a git repository: \(home)"))
    }
    let path = HomeTaskFolder.path(for: task, home: home)
    do {
      return .success(TaskWorkplace(path: path, created: try HomeTaskFolder.prepare(path)))
    } catch {
      return .failure(.failed("cannot create \(path): \(error.localizedDescription)"))
    }
  }

  /// 用意できた作業場でタスクを進行中にして付け、agent のタブを選ばずに起こす。用意の間にタスクか workspace が
  /// 消えていれば、タブは起こさない。作業場がほかのタスクのものか、作業中・入力待ちの
  /// agent がいる（2 体目を起こさず、そのタブへ `prompt_agent` で頼む）なら拒む。
  private func beginTaskWork(
    _ taskId: Int, in workspaceId: UUID, at workplace: TaskWorkplace, agent: ResolvedAgent,
    firstInput: String?
  ) -> Result<Any, ControlError> {
    guard !isTerminatingHarness else {
      return .failure(ControlServer.applicationTerminating)
    }
    guard let worktree = TaskWorktree(directory: workplace.path) else {
      return .failure(ControlError(code: -32000, message: "not a directory: \(workplace.path)"))
    }
    guard let index = workspaces.firstIndex(where: { $0.id == workspaceId }) else {
      return .failure(ControlError(code: -32000, message: "the task's workspace was removed"))
    }
    // begin も同じ確認をするが、ほかのタスクの作業場であることを理由に、作業中の agent の案内より
    // 先に拒むため、ここで確かめる。
    if let error = runTaskStoreAction({ () throws(TaskStoreError) in
      try TaskStore.checkWorktree(worktree, of: taskId, against: taskStore.tasks)
    }) {
      return .failure(error)
    }
    if let error = busyAgentError(in: worktree) {
      return .failure(error)
    }
    if let error = runTaskStoreAction({ () throws(TaskStoreError) in
      try taskStore.begin(taskId, worktree: worktree)
    }) {
      return .failure(error)
    }
    guard
      let task = taskStore.tasks.first(where: { $0.id == taskId }),
      let opened = openTab(
        workspaceIndex: index, cwd: worktree.path,
        command: AgentCatalog.startCommand(agent, firstInput: firstInput),
        env: agentLauncher.launchEnvironment, selection: .unselected)
    else { return .failure(ControlError(code: -32000, message: "spawn failed")) }
    var result: [String: Any] = [
      "task": taskJSON(task), "workdir": worktree.path, "created": workplace.created,
      "tabId": opened.tabId, "workspaceId": opened.workspaceId.uuidString,
      "agent": agent.controlDict,
    ]
    if let repo = workplace.repo { result["repo"] = repo }
    if let branch = worktree.currentBranch { result["branch"] = branch }
    return .success(result)
  }

  private struct BusyAgentTab {
    let tabId: Int
    let state: String
    let kind: TabState.Kind
  }

  private func busyAgentError(in worktree: TaskWorktree) -> ControlError? {
    guard let busy = busyAgentTab(in: worktree) else { return nil }
    let message =
      switch busy.kind {
      case .terminal:
        "an agent is \(busy.state) in \(worktree.path) (tab \(busy.tabId)); use prompt_agent"
      case .harness:
        "a harness agent is \(busy.state) in \(worktree.path) (tab \(busy.tabId)); operate it in the GUI"
      }
    return ControlError(code: -32602, message: message)
  }

  /// 作業場で作業中・入力待ちの agent のタブ（その場で全タブから引く。索引は合流点まで古いことがある）。
  private func busyAgentTab(in worktree: TaskWorktree) -> BusyAgentTab? {
    store.allTabs().lazy.compactMap { ref -> BusyAgentTab? in
      let tab = ref.tab
      guard tab.groupKey == worktree.path else { return nil }
      switch tab.body {
      case .terminal:
        guard let state = tab.agentState, state == "working" || state == "waiting" else {
          return nil
        }
        return BusyAgentTab(tabId: tab.id, state: state, kind: .terminal)
      case .harness(let body):
        if let state = tab.agentState {
          guard state == "working" || state == "waiting" else { return nil }
          return BusyAgentTab(tabId: tab.id, state: state, kind: .harness)
        }
        let isStarting = MainActor.assumeIsolated {
          body.isConnecting
            || self.harnessHubRegistry.isStarting(conversationId: body.conversationId.uuidString)
        }
        guard isStarting else { return nil }
        return BusyAgentTab(tabId: tab.id, state: "working", kind: .harness)
      }
    }.first
  }

  private func runTaskStoreAction(_ body: () throws(TaskStoreError) -> Void) -> ControlError? {
    do throws(TaskStoreError) {
      try body()
      return nil
    } catch {
      switch error {
      case .notFound(let id):
        return Self.taskNotFound(id)
      case .invalid(let message):
        return ControlError(code: -32602, message: message)
      }
    }
  }

  private static func taskNotFound(_ id: Int) -> ControlError {
    ControlError(code: -32004, message: "task not found: \(id)")
  }
}
