import XCTest

@testable import Orbe

extension WorktreePaletteTests {
  private func gitHubModel(
    _ edit: (inout [GitHubOpenItem], inout [GitHubOpenItem]) -> Void = { _, _ in },
    planner: ((WorktreePaletteRepository) -> WorktreeBranchPlanner)? = nil
  ) -> WorktreePaletteModel {
    makeModel(.repository(gitHubRepository(edit, planner: planner)))
  }

  private func gitHubRepository(
    _ edit: (inout [GitHubOpenItem], inout [GitHubOpenItem]) -> Void = { _, _ in },
    planner: ((WorktreePaletteRepository) -> WorktreeBranchPlanner)? = nil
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

  func testANumberSelectsTheItemWithExactlyThatNumber() {
    let p = gitHubModel()
    type(p, "#218")
    XCTAssertEqual(p.labels.first, "origin/feat/session-restore", "前提: PR #218 のブランチの行が先に並ぶ")
    XCTAssertEqual(p.selectedItem?.label, "#218")

    p.selectCategory(.pullRequests)
    type(p, "#21")
    XCTAssertEqual(p.selectedItem?.label, "#218", "ぴったりの項目が無ければ一致した項目の先頭")
  }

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

  func testCrossCategoryHintAppearsOnlyWhenThisCategoryHasNoMatch() {
    let p = gitHubModel()
    p.selectCategory(.issues)
    type(p, "mcp-automation")
    XCTAssertEqual(p.listSummary.crossCategoryCount, 1)
    type(p, "パレット")
    XCTAssertNil(p.listSummary.crossCategoryCount)
  }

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

  func testAGitRebuildAfterAGitHubOnlyRebuildKeepsTheSelectedItem() {
    let fetching: (WorktreePaletteRepository) -> WorktreeBranchPlanner = {
      $0.planner.with(remoteFetchLanded: false)
    }
    let p = gitHubModel(planner: fetching)
    p.selectCategory(.issues)
    p.setSource(
      .repository(
        gitHubRepository({ issues, _ in issues.insert(newIssue, at: 0) }, planner: fetching)))
    XCTAssertEqual(p.selectedItem?.label, "#221", "前提: GitHub だけの差し替えでは保つ")

    p.setSource(.repository(gitHubRepository { issues, _ in issues.insert(newIssue, at: 0) }))

    XCTAssertEqual(p.labels.first, "#222", "前提: 規則が選ぶのは届いた #222")
    XCTAssertEqual(p.selectedItem?.label, "#221")
  }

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
      .repository(gitHubRepository({ issues, _ in issues.insert(zeta, at: 0) }, planner: fetching)))
    XCTAssertEqual(p.selectedItem?.label, "zeta")

    p.setSource(.repository(gitHubRepository { issues, _ in issues.insert(zeta, at: 0) }))

    XCTAssertEqual(p.labels, ["zeta", "#223"], "前提: 規則が選ぶのは届いた #223")
    XCTAssertEqual(p.selectedItem?.isCreate, true)
  }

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

  func testIssueDestinationCollisionUsesTheCreationErrorInTheFooter() {
    let path = NSHomeDirectory() + "/wt/issue-221"
    for branch in ["issue-221", nil] as [String?] {
      let repository = WorktreePaletteRepository.designSample { input in
        input.worktrees.append(
          GitWorktree(path: path, branch: branch, head: "1", isMain: false, isPrunable: true))
      }.withDesignGitHub(now: Date(timeIntervalSince1970: 1_780_000_000))
      let model = makeModel(.repository(repository))
      model.onExecute = { _, _ in XCTFail("作成先が使用中です") }
      model.selectCategory(.issues)
      XCTAssertEqual(
        model.selectedItemPlan, .unavailable(.worktreePathOccupied(path: path, branch: branch)))
      XCTAssertFalse(model.showsBaseChoices)
      let failure = GitFailure.worktreePathOccupied(path: path, branch: branch)
      for language in Language.allCases {
        let localization = LocalizationStore(language: language)
        XCTAssertEqual(model.footerError(localization), failure.text(localization))
      }
      model.submit()
      model.move(1)
      XCTAssertNil(model.footerError(LocalizationStore(language: .ja)))
    }
  }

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
      executed,
      [
        .remoteBranch(
          GitRemoteBranchRef(remote: "origin", branch: "feat/session-restore"),
          existingWorktree: nil)
      ])

    p.jump(1)
    XCTAssertEqual(p.selectedItem?.label, "#200")
    XCTAssertEqual(
      p.selectedItemPlan, .unavailable(.noRemote(GitHubRepoName(nameWithOwner: "guest/orbe"))))
    p.submit()
    XCTAssertEqual(executed.count, 1, "開けない PR では何もしない")
    p.toggleFirstInput()
    XCTAssertTrue(p.passesFirstInput, "開けない PR では ⌘I も効かない")
  }

  func testAPendingIssueIsHeldAndSettledWithTheSameItem() throws {
    let p = gitHubModel(planner: { $0.planner.with(remoteFetchLanded: false) })
    var executed: [WorktreeDestination] = []
    p.onExecute = { destination, _ in executed.append(destination) }
    p.selectCategory(.issues)
    XCTAssertEqual(p.selectedItemPlan, .pending)

    p.submit()
    XCTAssertTrue(p.isAwaitingItemBranch)
    XCTAssertTrue(executed.isEmpty)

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
