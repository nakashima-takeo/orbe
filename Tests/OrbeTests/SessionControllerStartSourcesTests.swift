import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class SessionControllerStartSourcesTests: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport

  let clock = ManualClock()
  let ids = (main: UUID(), other: UUID())
  let gitHub = StartSourceGitHub()
  var repo: TempGitRepo!
  var remote: LocalGitHubRemote!
  var tabTerminals: TabTerminalsFake!
  var windowController: WindowController!
  var session: SessionController!
  private var previousPATH: (any ShellPATHProviding)!

  override func setUpWithError() throws {
    try super.setUpWithError()
    previousPATH = ShellPATH.shared
    try stageGh()
    repo = try TempGitRepo()
    remote = try LocalGitHubRemote(
      StartSourceGitHub.repo.value, branches: ["feat", "pr-head"], in: repo.root,
      scratch: TestScratch.caseDir.path)
    try start(in: repo.root)
  }

  override func tearDown() {
    FileManager.default.createFile(atPath: gate, contents: nil)
    session.beginTerminationGuard()
    session.finalizeHarnessForTermination()
    windowController = nil
    session = nil
    ShellPATH.shared = previousPATH
    super.tearDown()
  }

  func start(in folder: String) throws {
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
    var global = SettingsLayer()
    global[try XCTUnwrap(SettingKeys.agentLaunchCommand(for: "claude"))] = "claude"
    SettingsPersistence.saveGlobal(global)
    XCTAssertTrue(
      WorkspacePersistence.save(
        WorkspacesFile(
          version: WorkspacePersistence.version, activeWorkspace: 0,
          workspaces: [
            WorkspaceState(
              name: "main", rootPath: folder, activeTab: 1,
              tabs: [.terminal(cwd: folder, id: 1), .terminal(cwd: "/usr", id: 2)], id: ids.main),
            WorkspaceState(
              name: "other", rootPath: "/usr", activeTab: 0,
              tabs: [.terminal(cwd: "/usr", id: 3)], id: ids.other),
          ])))
    tabTerminals = TabTerminalsFake()
    session = SessionController(
      terminals: tabTerminals, clock: clock.makeTimers().clock, gitHub: GitHubCLI(),
      openLists: gitHub.lists)
    windowController = WindowController(
      session: session, window: OrbeWindowFake(), presentsUI: false)
    pumpMain(until: { session.agentLauncher.hasResolvedCatalog }, "検出が終わらない")
  }

  private func scratch(_ name: String) -> String {
    TestScratch.caseDir.appendingPathComponent(name).path
  }

  private func stageGh() throws {
    try script(
      "bin/gh",
      """
      echo "$@" >> "\(scratch("gh.log"))"
      [ "$1" = auth ] || echo '{"data":{"repository":{"nameWithOwner":"acme/app"}}}'
      """)
    let path = scratch("bin") + ":/usr/bin:/bin"
    ShellPATH.shared = ShellPATH(probe: { path })
  }

  private var ghProbeCount: Int {
    let log = (try? String(contentsOfFile: scratch("gh.log"), encoding: .utf8)) ?? ""
    return log.split(separator: "\n").filter { $0.hasPrefix("auth") }.count
  }

  @discardableResult
  func script(_ name: String, _ body: String) throws -> String {
    let path = scratch(name)
    try FileManager.default.createDirectory(
      atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try "#!/bin/sh\n\(body)\n".write(toFile: path, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    return path
  }

  var gate: String { scratch("gate") }
  var waitingAtGate: String {
    """
    : > "\(gate).reached"
    while [ ! -e "\(gate)" ] && [ -d "\(TestScratch.caseDir.path)" ]; do sleep 0.05; done
    """
  }
  var hasReachedGate: Bool { FileManager.default.fileExists(atPath: gate + ".reached") }

  func holdFetches() throws {
    repo.git(["config", "core.sshCommand", try script("held-ssh", waitingAtGate + "\nexit 1")])
  }

  func destination(_ branch: String) -> String {
    WorktreePathTemplate.resolve(
      template: WorktreePathTemplate.defaultTemplate, repoPath: repo.root,
      slug: WorktreePathTemplate.slug(forBranch: branch))
  }

  @discardableResult
  func addWorktree(_ branch: String, at path: String? = nil) -> String {
    let path = path ?? scratch("made-" + branch.replacingOccurrences(of: "/", with: "-"))
    XCTAssertTrue(repo.git(["worktree", "add", "-q", "-b", branch, path]).isSuccess)
    return GitWorktreeRoot.normalizedPath(path)
  }

  func markAsBeingCreated(_ worktree: String) throws {
    let gitDir = try XCTUnwrap(GitWorktreeOperationProbe.gitDir(worktreeAt: worktree))
    try "initializing".write(toFile: gitDir + "/locked", atomically: true, encoding: .utf8)
  }

  func sources(refresh: Bool? = nil) throws -> StartSources {
    let request = StartSourcesRequest(workspaceId: ids.main, refresh: refresh)
    return try Support.awaitMain { try await self.session.controlStartSources(request) }
  }

  func testTheSourcesThatCanStartAreListedByKind() throws {
    repo.git(["branch", "topic"])
    addWorktree("issue/7")
    gitHub.issues = [.issue(12), .issue(7)]
    gitHub.pullRequests = [.pullRequest(34, head: "pr-head")]
    XCTAssertEqual(
      try sources(),
      StartSources(
        newBranch: .init(id: "new"),
        branches: .init(items: [
          .init(id: "branch:issue/7", title: "issue/7", hasWorktree: true),
          .init(id: "branch:main", title: "main", hasWorktree: true),
          .init(id: "branch:topic", title: "topic", hasWorktree: false),
          .init(id: "remote:origin/feat", title: "origin/feat", hasWorktree: false),
          .init(id: "remote:origin/pr-head", title: "origin/pr-head", hasWorktree: false),
        ]),
        issues: .init(items: [
          .init(
            id: "issue:12", number: 12, title: "issue 12", hasWorktree: false,
            prompt: "Issue #12 に取り掛かってください。内容は gh で読んでください: "
              + "https://github.com/acme/app/issues/12"),
          .init(
            id: "issue:7", number: 7, title: "issue 7", hasWorktree: true,
            prompt: "Issue #7 に取り掛かってください。内容は gh で読んでください: "
              + "https://github.com/acme/app/issues/7"),
        ]),
        pullRequests: .init(items: [
          .init(
            id: "pr:34", number: 34, title: "pr 34", hasWorktree: false,
            prompt: "PR #34 のブランチです。内容は gh で読んでください: "
              + "https://github.com/acme/app/pull/34")
        ])))
  }

  func testSourcesThatCannotStartAreNotListed() throws {
    try script("bin/gh", "exit 1")
    try markAsBeingCreated(addWorktree("creating"))
    try markAsBeingCreated(addWorktree("issue/7"))
    try FileManager.default.removeItem(atPath: addWorktree("lost"))
    addWorktree("neighbor", at: destination("a/b"))
    repo.git(["branch", "a/b"])
    XCTAssertTrue(
      repo.git(["worktree", "add", "-q", "--detach", repo.root + "-detached"]).isSuccess)
    repo.git(["branch", "feat"])
    gitHub.issues = [.issue(7)]
    gitHub.pullRequests = [
      .pullRequest(1, head: "gone", repo: nil),
      .pullRequest(2, head: "x", repo: GitHubRepoName(nameWithOwner: "fork/app")),
      .pullRequest(3, head: "feat"),
    ]
    let listed = try sources()
    XCTAssertEqual(
      listed.branches.items.map(\.id),
      ["branch:feat", "branch:main", "branch:neighbor", "remote:origin/pr-head"])
    XCTAssertEqual(listed.issues, .init())
    XCTAssertEqual(
      listed.pullRequests, .init(), "origin の同じブランチかを確かめられない手元のブランチは使わない")
  }

  func testBranchesAreListedWithTheReasonWhenGitHubIsUnavailable() throws {
    gitHub.repository = .failure(.ghUnauthed)
    let listed = try sources()
    let reason = "gh が認証されていません — gh auth login で認証してください"
    XCTAssertEqual(
      listed.branches.items.map(\.id),
      ["branch:main", "remote:origin/feat", "remote:origin/pr-head"])
    XCTAssertNil(listed.branches.message)
    XCTAssertEqual(listed.issues, .init(message: reason))
    XCTAssertEqual(listed.pullRequests, .init(message: reason))
  }

  func testWhatWasReadBeforeAFailureIsListedWithTheReason() throws {
    gitHub.issues = [.issue(12)]
    XCTAssertNil(try sources().issues.message)
    gitHub.fails = true
    let listed = try sources()
    XCTAssertEqual(listed.issues.items.map(\.id), ["issue:12"])
    XCTAssertNotNil(listed.issues.message)
  }

  func testAFolderOutsideGitOnlyGivesTheReason() throws {
    try start(in: "/usr")
    let reason = "git リポジトリを解決できませんでした"
    for refresh in [true, false] {
      XCTAssertEqual(
        try sources(refresh: refresh), StartSources(branches: .init(message: reason)))
    }
    XCTAssertEqual(
      try startConversation(from: "new"), StartConversationReply(outcome: .failed, message: reason))
    XCTAssertEqual(gitHub.asked, 0)
    XCTAssertThrowsError(
      try Support.awaitMain {
        try await self.session.controlStartSources(StartSourcesRequest(workspaceId: UUID()))
      }
    ) { XCTAssertEqual(($0 as? ControlError)?.code, -32004) }
  }

  func testTheListIsReturnedInTenSecondsWithWhatIsKnown() throws {
    try holdFetches()
    gitHub.isHeld = true
    var listed: StartSources?
    Task { listed = try? await self.session.controlStartSources(.init(workspaceId: self.ids.main)) }
    pumpMain(until: { gitHub.asked == 1 && hasReachedGate }, "問い合わせが始まらない")
    clock.advance(by: 9)
    nextTurn()
    XCTAssertNil(listed)
    clock.advance(by: 1)
    pumpMain(until: { listed != nil }, "10 秒で返らない")
    let overdue = "取得に時間がかかっています。読み込み直すと、続きが表示されます。"
    XCTAssertEqual(
      listed,
      StartSources(
        newBranch: .init(id: "new"),
        branches: .init(
          items: [.init(id: "branch:main", title: "main", hasWorktree: true)], message: overdue),
        issues: .init(message: overdue), pullRequests: .init(message: overdue)))
  }

  func testTheLocalListNeitherFetchesNorAsksGitHub() throws {
    repo.git(["branch", "topic"])
    gitHub.issues = [.issue(12)]
    gitHub.pullRequests = [.pullRequest(34, head: "topic")]
    let first = try sources(refresh: false)
    XCTAssertEqual(
      first,
      StartSources(
        newBranch: .init(id: "new"),
        branches: .init(items: [
          .init(id: "branch:main", title: "main", hasWorktree: true),
          .init(id: "branch:topic", title: "topic", hasWorktree: false),
        ])))
    XCTAssertEqual(gitHub.asked, 0)

    let refreshed = try sources()
    XCTAssertEqual(remote.fetchCount, 1, "手元だけの一覧は、返した後も fetch しない")
    XCTAssertEqual(
      ghProbeCount, 1,
      "手元だけの一覧は、返した後も gh を呼ばない（読み込み直しは、PR #34 を照合するため、自分の gh の結果を待ってから返る）")
    XCTAssertEqual(gitHub.asked, 1)
    let second = try sources(refresh: false)
    XCTAssertEqual(second.issues, refreshed.issues)
    XCTAssertEqual(second.branches, refreshed.branches)
    XCTAssertEqual(gitHub.asked, 1)

    for id in [try XCTUnwrap(first.branches.items.last).id, "issue:12"] {
      XCTAssertEqual(try startConversation(from: id).outcome, .started, id)
    }
  }

  func testAWorktreeBeingCreatedDoesNotHoldTheListOrAnExistingWorktree() throws {
    let key = try repo.open().worktreeQueueKey
    var leave: (() -> Void)?
    GitWorktreeQueue.enter(key) { _, done in leave = done }
    pumpMain(until: { leave != nil })
    defer { leave?() }
    XCTAssertEqual(try sources().branches.items.first?.id, "branch:main")
    XCTAssertEqual(try startConversation(from: "branch:main").outcome, .started)
  }
}

final class StartSourceGitHub {
  static let repo = GitHubRepoName(nameWithOwner: "acme/app")

  var repository: Result<GitHubRepoName, GitHubRepositoryUnavailable> = .success(repo)
  var issues: [GitHubOpenItem] = []
  var pullRequests: [GitHubOpenItem] = []
  var fails = false
  var isHeld = false
  private var held: [() -> Void] = []
  private(set) var asked = 0
  private(set) lazy var lists = GitHubOpenLists(
    source: GitHubOpenLists.Source(
      defaultRepository: { _, completion in
        self.asked += 1
        self.answer { completion(self.repository) }
      },
      openItems: { _, kind, page, finished in
        self.answer {
          if !self.fails { page(kind == .issue ? self.issues : self.pullRequests) }
          finished(!self.fails)
        }
      },
      reviewRequests: { _, _ in }),
    viewer: GitHubViewer())

  private func answer(_ body: @escaping () -> Void) {
    if isHeld { held.append(body) } else { body() }
  }

  func deliver() {
    let answers = held
    held = []
    for answer in answers { answer() }
  }
}

extension GitHubOpenItem {
  static func issue(_ number: Int) -> Self { item(number, "issue \(number)", nil) }

  static func pullRequest(
    _ number: Int, head: String, repo: GitHubRepoName? = StartSourceGitHub.repo
  ) -> Self {
    item(
      number, "pr \(number)",
      PullRequest(
        isDraft: false, review: nil, checks: nil, headRefName: head, headRepository: repo,
        baseRefName: "main", additions: 0, deletions: 0))
  }

  private static func item(_ number: Int, _ title: String, _ pullRequest: PullRequest?) -> Self {
    Self(
      number: number, title: title, updatedAt: Date(timeIntervalSince1970: 0), author: nil,
      bodyText: "", assignees: [], labels: [], pullRequest: pullRequest)
  }
}
