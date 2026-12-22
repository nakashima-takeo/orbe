import XCTest

@testable import Orbe

/// Issue・PR の行（見本の #221・#219・#207 の Issue と #218・#215・#211 の PR。自分は `me`）。
///
/// 壊れると何が起きるか: 一覧に Issue・PR が出ないか、別のカテゴリに混ざる。札や件数が検索と食い違う。新しい
/// ブランチを作るつもりの ↵ がタイトルの一致した Issue で起動する。一覧のページが届いた瞬間に選択が別の項目へ移り、
/// 押した ↵ が別の Issue で起動する。`⌘I` を切っても最初の入力が渡る。開けない PR の ↵ で何かが作られる。
extension WorktreePaletteTests {
  private func gitHubModel(
    planner: ((WorktreePaletteRepository) -> WorktreeBranchPlanner)? = nil,
    _ edit: (inout [GitHubOpenItem], inout [GitHubOpenItem]) -> Void = { _, _ in }
  ) -> WorktreePaletteModel {
    makeModel(.repository(gitHubRepository(planner: planner, edit)))
  }

  private func gitHubRepository(
    planner: ((WorktreePaletteRepository) -> WorktreeBranchPlanner)? = nil,
    _ edit: (inout [GitHubOpenItem], inout [GitHubOpenItem]) -> Void = { _, _ in }
  ) -> WorktreePaletteRepository {
    var sample = WorktreePaletteRepository.designSample()
    if let planner {
      sample = WorktreePaletteRepository(
        name: sample.name, branches: sample.branches,
        baseFacts: sample.baseFacts, baseCandidates: sample.baseCandidates,
        defaultBranch: sample.defaultBranch, planner: planner(sample), gitHub: sample.gitHub)
    }
    return sample.withDesignGitHub(now: Date(timeIntervalSince1970: 1_780_000_000), edit)
  }

  /// 後から届く Issue。
  private var newIssue: GitHubOpenItem {
    GitHubOpenItem(
      number: 222, title: "new", updatedAt: Date(timeIntervalSince1970: 1_780_000_000),
      author: "me", bodyText: "", assignees: [], labels: [], pullRequest: nil)
  }

  private func type(_ p: WorktreePaletteModel, _ query: String) {
    p.query = query
    p.onQueryChanged()
  }

  private func titles(_ p: WorktreePaletteModel) -> [WorktreePaletteSection.Title?] {
    p.visibleSections.map(\.title)
  }

  // MARK: - 一覧

  /// すべては Branches の後に Issues と Pull requests の欄を出す。Issues・PRs は見出しの無いその種別の項目だけを出す。
  func testCategoriesShowTheirOwnItems() {
    let p = gitHubModel()
    XCTAssertEqual(
      titles(p), [nil, .branches(repository: "orbe"), .issues, .pullRequests])

    p.selectCategory(.issues)
    XCTAssertEqual(p.labels, ["#221", "#219", "#207"])
    XCTAssertEqual(titles(p), [nil])
    p.selectCategory(.pullRequests)
    XCTAssertEqual(p.labels, ["#218", "#215", "#211"])
  }

  /// `#` の後が数字だけの入力は番号の前方一致になる（ブランチの行も、その行に出す PR の番号で一致する）。日本語の語は
  /// タイトルの部分一致で探す。
  func testSearchMatchesNumberPrefixesAndTitles() {
    let p = gitHubModel()
    type(p, "#21")
    XCTAssertEqual(
      p.labels,
      [
        "origin/feat/session-restore", "feat/issue-212", "fix/tab-plus", "#219", "#218", "#215",
        "#211",
      ])
    type(p, "パレット")
    XCTAssertEqual(p.labels, ["#219"])
  }

  /// 番号の入力では、どのカテゴリでも番号がぴったりの項目を選ぶ（その PR 番号を持つブランチの行や、前方一致で先に
  /// 並ぶ項目より上）。
  func testANumberSelectsTheItemWithExactlyThatNumber() {
    let p = gitHubModel()
    type(p, "#218")
    XCTAssertEqual(p.labels.first, "origin/feat/session-restore", "前提: PR #218 のブランチの行が先に並ぶ")
    XCTAssertEqual(p.selectedItem?.label, "#218")

    p.selectCategory(.pullRequests)
    type(p, "#21")
    XCTAssertEqual(p.selectedItem?.label, "#218", "ぴったりの項目が無ければ一致した項目の先頭")
  }

  /// 番号がぴったりの項目が後から届いたら、選択を動かしていない間に限ってその項目を選び直す。
  func testAnItemWithExactlyTheTypedNumberArrivingLaterIsSelected() {
    let exact = GitHubOpenItem(
      number: 21, title: "old", updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
      author: "me", bodyText: "", assignees: [], labels: [], pullRequest: nil)
    let p = gitHubModel()
    p.selectCategory(.issues)
    type(p, "#21")
    XCTAssertEqual(p.selectedItem?.label, "#219")

    p.setSource(.repository(gitHubRepository { issues, _ in issues.append(exact) }))
    XCTAssertEqual(p.selectedItem?.label, "#21")

    let moved = gitHubModel()
    moved.selectCategory(.issues)
    type(moved, "#21")
    moved.move(1)
    let chosen = moved.selectedItem?.label
    moved.setSource(.repository(gitHubRepository { issues, _ in issues.append(exact) }))
    XCTAssertEqual(moved.selectedItem?.label, chosen, "動かした選択は保つ")
  }

  /// 札は検索で絞った後の数を数え、オンの札のどれかに当たる項目を出す。自分が分からなければ数えない。
  func testChipsCountAfterTheSearchAndCombineWithOr() throws {
    let p = gitHubModel()
    p.selectCategory(.issues)
    var chips = try XCTUnwrap(p.listSummary.chipBar).chips
    XCTAssertEqual(chips.map(\.count), [2, 2], "担当が自分（#221・#219）・作成者が自分（#221・#207）")

    p.toggleFilter(.assigned)
    XCTAssertEqual(p.labels, ["#221", "#219"])
    p.toggleFilter(.authored)
    XCTAssertEqual(p.labels, ["#221", "#219", "#207"], "どれかに当たれば出す")

    type(p, "worktree")
    chips = try XCTUnwrap(p.listSummary.chipBar).chips
    XCTAssertEqual(chips.map(\.count), [0, 1], "検索で残った #207 だけを数える")

    var repository = gitHubRepository()
    repository.gitHub.login = nil
    let unknown = makeModel(.repository(repository))
    unknown.selectCategory(.issues)
    XCTAssertEqual(try XCTUnwrap(unknown.listSummary.chipBar).chips.map(\.count), [nil, nil])
  }

  /// 「レビュー依頼」の札は、自分にレビューを頼んでいる PR だけを数えて出す。レビュー依頼の PR 番号がまだ届いていなければ数えない。
  func testReviewRequestedChipShowsOnlyThePullRequestsAskingForMyReview() throws {
    let count = { (p: WorktreePaletteModel) in
      try XCTUnwrap(p.listSummary.chipBar?.chips.first { $0.filter == .reviewRequested }).count
    }
    let p = gitHubModel()
    p.selectCategory(.pullRequests)
    XCTAssertEqual(try count(p), 2)
    p.toggleFilter(.reviewRequested)
    XCTAssertEqual(p.labels, ["#218", "#211"])

    var repository = gitHubRepository()
    repository.gitHub.reviewRequests = nil
    let unknown = makeModel(.repository(repository))
    unknown.selectCategory(.pullRequests)
    XCTAssertNil(try count(unknown))
  }

  /// 今のカテゴリに一致が無く、すべてには一致があるときだけ、すべての件数を案内する。
  func testCrossCategoryHintAppearsOnlyWhenThisCategoryHasNoMatch() {
    let p = gitHubModel()
    p.selectCategory(.issues)
    type(p, "mcp-automation")
    XCTAssertEqual(p.listSummary.crossCategoryCount, 1)
    type(p, "パレット")
    XCTAssertNil(p.listSummary.crossCategoryCount)
  }

  // MARK: - 選択の規則

  /// すべてで新しいブランチの名前を打つと、タイトルやラベルが一致した Issue より作成行が選ばれる。番号を打つと、
  /// 番号の一致した項目が選ばれる。Issues では一致した項目が作成行より先に選ばれる。
  func testTypingANewBranchNameSelectsTheCreateRowOutsideIssues() throws {
    let p = gitHubModel()
    type(p, "chrome")
    p.applyBranchNameCheck("chrome", isValid: true)
    XCTAssertTrue(p.items.contains { $0.label == "#221" }, "前提: ラベルの一致で #221 も残る")
    XCTAssertEqual(p.selectedItem?.isCreate, true)

    type(p, "#219")
    XCTAssertEqual(p.selectedItem?.label, "#219")

    p.selectCategory(.issues)
    type(p, "chrome")
    p.applyBranchNameCheck("chrome", isValid: true)
    XCTAssertEqual(p.selectedItem?.label, "#221")
  }

  /// すべてで名前を打った直後、作成行を出すかが決まる前の ↵ は、タイトルの一致で選んだ Issue で起動せず、答えを
  /// 待つ。有効な名前なら作成行で決着する。
  func testEnterBeforeTheNameIsAnsweredWaitsInsteadOfStartingATitleMatch() {
    let p = gitHubModel()
    var executed: [WorktreeDestination] = []
    p.onExecute = { destination, _ in executed.append(destination) }
    type(p, "chrome")
    XCTAssertEqual(p.selectedItem?.label, "#221", "前提: 答えの前はラベルの一致した Issue を選んでいる")

    p.submit()
    XCTAssertTrue(executed.isEmpty)
    p.applyBranchNameCheck("chrome", isValid: true)
    XCTAssertEqual(executed.first?.isNewBranch(named: "chrome"), true)
  }

  /// GitHub の一覧だけが変わった組み直しでは、利用者が選択を動かしていなくても、同じ項目を選んだまま保つ。
  func testAGitHubOnlyRebuildKeepsTheSelectedItem() {
    let p = gitHubModel()
    p.selectCategory(.issues)
    XCTAssertEqual(p.selectedItem?.label, "#221")

    p.setSource(.repository(gitHubRepository { issues, _ in issues.insert(newIssue, at: 0) }))

    XCTAssertEqual(p.labels.first, "#222", "前提: 届いた項目が先頭に入る")
    XCTAssertEqual(p.selectedItem?.label, "#221")
  }

  /// GitHub だけの差し替えで保った Issue は、続く git の着地（提示時の fetch の着地）で入力の規則を当て直しても、
  /// 届いた別の Issue へ移らない。
  func testAGitRebuildAfterAGitHubOnlyRebuildKeepsTheSelectedItem() {
    let fetching: (WorktreePaletteRepository) -> WorktreeBranchPlanner = {
      $0.planner.with(remoteFetchLanded: false)
    }
    let p = gitHubModel(planner: fetching)
    p.selectCategory(.issues)
    p.setSource(
      .repository(
        gitHubRepository(planner: fetching) { issues, _ in issues.insert(newIssue, at: 0) }))
    XCTAssertEqual(p.selectedItem?.label, "#221", "前提: GitHub だけの差し替えでは保つ")

    p.setSource(.repository(gitHubRepository { issues, _ in issues.insert(newIssue, at: 0) }))

    XCTAssertEqual(p.labels.first, "#222", "前提: 規則が選ぶのは届いた #222")
    XCTAssertEqual(p.selectedItem?.label, "#221")
  }

  /// GitHub だけの差し替えで保った作成行も、続く git の着地で、届いた Issue へ移らない。
  func testAGitRebuildAfterAGitHubOnlyRebuildKeepsTheCreateRow() {
    let fetching: (WorktreePaletteRepository) -> WorktreeBranchPlanner = {
      $0.planner.with(remoteFetchLanded: false)
    }
    let zeta = GitHubOpenItem(
      number: 223, title: "zeta", updatedAt: Date(timeIntervalSince1970: 1_780_000_000),
      author: "me", bodyText: "", assignees: [], labels: [], pullRequest: nil)
    let p = gitHubModel(planner: fetching)
    p.selectCategory(.issues)
    type(p, "zeta")
    p.applyBranchNameCheck("zeta", isValid: true)
    XCTAssertEqual(p.selectedItem?.label, "zeta", "前提: 一致する Issue が無いので作成行")
    p.setSource(
      .repository(gitHubRepository(planner: fetching) { issues, _ in issues.insert(zeta, at: 0) }))
    XCTAssertEqual(p.selectedItem?.label, "zeta")

    p.setSource(.repository(gitHubRepository { issues, _ in issues.insert(zeta, at: 0) }))

    XCTAssertEqual(p.labels, ["zeta", "#223"], "前提: 規則が選ぶのは届いた #223")
    XCTAssertEqual(p.selectedItem?.isCreate, true)
  }

  /// GitHub の一覧を使えなくなっても（オフラインなど）、前回の一覧があれば出して「更新に失敗」を添える。前回の一覧も
  /// 無ければ、使えない理由を出す。
  func testUnavailableGitHubKeepsThePreviousListOrSaysWhy() throws {
    var offline = gitHubRepository()
    offline.gitHub.resolution = .unavailable(.notFound)
    let p = makeModel(.repository(offline))
    p.selectCategory(.issues)
    XCTAssertEqual(p.labels, ["#221", "#219", "#207"])
    XCTAssertEqual(try XCTUnwrap(p.listSummary.chipBar).status, .stale)
    XCTAssertNil(p.listSummary.gitHubNote)

    offline.gitHub.issues = GitHubOpenLists.List()
    p.setSource(.repository(offline))
    XCTAssertEqual(p.labels, [])
    XCTAssertEqual(p.listSummary.gitHubNote, .unavailable(.notFound))
  }

  // MARK: - 決定

  /// Issue の ↵ は、手元に無ければ選んでいるベースから `issue/<N>` を作り、番号と URL を最初の入力の元として渡す。
  /// `⌘I` で切ると渡さない。
  func testIssueCreatesItsBranchAndPassesTheFirstInputUnlessTurnedOff() throws {
    let p = gitHubModel()
    var executed: [(WorktreeDestination, WorktreePaletteFirstInput.Subject?)] = []
    p.onExecute = { executed.append(($0, $1)) }
    p.selectCategory(.issues)
    XCTAssertEqual(p.selectedItemPlan, .create(name: "issue/221"))
    XCTAssertTrue(p.showsBaseChoices)

    p.submit()
    let id = try XCTUnwrap(GitHubItemID(repo: "orbe-dev/orbe", number: 221))
    XCTAssertEqual(executed.first?.0.isNewBranch(named: "issue/221"), true)
    XCTAssertEqual(executed.first?.1, WorktreePaletteFirstInput.Subject(item: id, kind: .issue))

    p.toggleFirstInput()
    p.submit()
    XCTAssertNil(executed.last?.1)
  }

  /// PR の ↵ は head のブランチを開く。手元の remote に無い fork の PR は、↵ も `⌘I` も何も起こさない。
  func testPullRequestOpensItsHeadAndAnUnopenableOneDoesNothing() {
    let p = gitHubModel { _, pullRequests in
      pullRequests.append(
        GitHubOpenItem(
          number: 200, title: "fork", updatedAt: Date(timeIntervalSince1970: 0), author: "guest",
          bodyText: "", assignees: [], labels: [],
          pullRequest: .init(
            isDraft: false, review: nil, checks: nil,
            headRefName: "patch-1", headRepository: GitHubRepoName(nameWithOwner: "guest/orbe"),
            baseRefName: "main", additions: 0, deletions: 0)))
    }
    var executed: [WorktreeDestination] = []
    p.onExecute = { destination, _ in executed.append(destination) }
    p.selectCategory(.pullRequests)

    p.submit()
    XCTAssertEqual(
      executed, [.remoteBranch(name: "origin/feat/session-restore", existingWorktree: nil)])

    p.jump(1)
    XCTAssertEqual(p.selectedItem?.label, "#200")
    XCTAssertEqual(
      p.selectedItemPlan, .unavailable(.noRemote(GitHubRepoName(nameWithOwner: "guest/orbe"))))
    p.submit()
    XCTAssertEqual(executed.count, 1, "開けない PR では何もしない")
    p.toggleFirstInput()
    XCTAssertTrue(p.passesFirstInput, "開けない PR では ⌘I も効かない")
  }

  /// 行き先がまだ決まらない Issue の ↵ は預かり、提示時の fetch が着地した組み直しで、押した項目で起動する。
  func testAPendingIssueIsHeldAndSettledWithTheSameItem() throws {
    let p = gitHubModel { $0.planner.with(remoteFetchLanded: false) }
    var executed: [WorktreeDestination] = []
    p.onExecute = { destination, _ in executed.append(destination) }
    p.selectCategory(.issues)
    XCTAssertEqual(p.selectedItemPlan, .pending)

    p.submit()
    XCTAssertTrue(p.isAwaitingItemBranch)
    XCTAssertTrue(executed.isEmpty)

    // fetch の着地と同じ組み直しで、押した #221 が一覧から消え、#222 が先頭に入る。
    p.setSource(
      .repository(
        gitHubRepository { issues, _ in
          issues.removeAll { $0.number == 221 }
          issues.insert(newIssue, at: 0)
        }))
    XCTAssertFalse(p.isAwaitingItemBranch)
    XCTAssertEqual(executed.count, 1)
    XCTAssertEqual(executed.first?.isNewBranch(named: "issue/221"), true)
  }

  /// `⌘I` は一覧で Issue・PR の行を選び、起動先が agent のときだけ効く。
  func testFirstInputToggleWorksOnlyOnItemRowsWithAnAgent() {
    let p = gitHubModel()
    p.toggleFirstInput()
    XCTAssertTrue(p.passesFirstInput, "本体の行では効かない")

    p.selectCategory(.issues)
    if let shell = p.targets.firstIndex(of: .shell) { p.chooseTarget(at: shell) }
    p.toggleFirstInput()
    XCTAssertTrue(p.passesFirstInput, "shell では効かない")

    p.chooseTarget(at: 0)
    p.toggleFirstInput()
    XCTAssertFalse(p.passesFirstInput)
  }
}

extension WorktreeDestination {
  fileprivate func isNewBranch(named name: String) -> Bool {
    if case .newBranch(name, _) = self { return true }
    return false
  }
}
