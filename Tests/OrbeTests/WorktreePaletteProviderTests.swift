import Darwin
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class WorktreePaletteProviderTests: OrbeTestCase {
  private var dir: URL!

  override func setUpWithError() throws {
    let created = TestScratch.caseDir
      .appendingPathComponent("orbe-wtprovider-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: created, withIntermediateDirectories: true)
    dir = URL(fileURLWithPath: String(cString: realpath(created.path, nil)))
  }

  func testInputGitExpandsToAnotherBranchHasNoCreateRow() throws {
    let repo = try makeRepository()
    XCTAssertTrue(run(["checkout", "-q", "-b", "feat"], cwd: repo).isSuccess)
    XCTAssertTrue(run(["checkout", "-q", "main"], cwd: repo).isSuccess)
    let expanded = run(["check-ref-format", "--branch", "@{-1}"], cwd: repo)
    XCTAssertTrue(expanded.isSuccess, "前提: git は成功として答える")
    XCTAssertEqual(
      expanded.stdoutText.trimmingCharacters(in: .newlines), "feat", "前提: 直前のブランチ名へ展開する")
    let model = WorktreePaletteModel()
    let provider = WorktreePaletteDataProvider(
      cwd: repo, model: model, localization: LocalizationStore(language: .ja),
      worktreeTemplate: WorktreePathTemplate.defaultTemplate, openLists: .idle())
    model.onCheckBranchName = { provider.checkBranchName($0) }
    provider.load()
    XCTAssertTrue(waitUntil(20) { model.newBranchRules != nil })

    for (name, creatable) in [("@{-1}", false), ("bad..name", false), ("topic/new", true)] {
      model.query = name
      model.onQueryChanged()
      XCTAssertTrue(waitUntil(20) { model.branchNameAnswer?.name == name }, "\(name) に答えが届く")
      XCTAssertEqual(
        model.items.contains { $0.action == .createBranch(name: name) }, creatable, name)
    }
  }

  func testALateAnswerDoesNotReplaceTheAnswerToALaterCheckOfTheSameName() throws {
    let repo = try makeRepository()
    let name = "topic/new"
    let clock = ManualClock()
    let runner = GitRunner(clock: clock.waits)
    func makePalette() -> (model: WorktreePaletteModel, provider: WorktreePaletteDataProvider) {
      let model = WorktreePaletteModel()
      model.query = name
      let provider = WorktreePaletteDataProvider(
        cwd: repo, model: model, localization: LocalizationStore(language: .ja),
        worktreeTemplate: WorktreePathTemplate.defaultTemplate, runner: runner,
        openLists: .idle())
      return (model, provider)
    }
    func checkWaitingForItsConfig(_ provider: WorktreePaletteDataProvider) -> FileHandle {
      let config = dir.appendingPathComponent("\(UUID().uuidString).fifo").path
      XCTAssertEqual(mkfifo(config, 0o600), 0)
      TestEnvironment.set(["GIT_CONFIG_GLOBAL": config])
      provider.checkBranchName(name)
      var writer: Int32 = -1
      pumpMain(
        until: {
          writer = Darwin.open(config, O_WRONLY | O_NONBLOCK)
          return writer >= 0
        }, "前提: git が設定の読み込みで止まる")
      TestEnvironment.set(["GIT_CONFIG_GLOBAL": "/dev/null"])
      return FileHandle(fileDescriptor: writer, closeOnDealloc: true)
    }
    func fail(_ config: FileHandle) throws {
      try config.write(contentsOf: Data("[".utf8))
      try config.close()
    }

    let askedTwice = makePalette()
    let askedOnce = makePalette()
    let earlier = checkWaitingForItsConfig(askedTwice.provider)
    let only = checkWaitingForItsConfig(askedOnce.provider)
    askedTwice.provider.checkBranchName(name)
    pumpMain(until: { askedTwice.model.branchNameAnswer?.isValid == true }, "後の確認の答えが届かない")

    try fail(earlier)
    pumpMain(until: { clock.asleep.count == 1 }, "前の確認の git が終わらない")
    try fail(only)
    pumpMain(
      until: { askedOnce.model.branchNameAnswer?.isValid == false }, "前提: 遅れた失敗も、答えとして届く")
    XCTAssertEqual(askedTwice.model.branchNameAnswer?.isValid, true, "前の確認の失敗が、後の答えを上書きする")
  }

  func testOutsideARepositoryListsOnlyThisDirectory() {
    let model = WorktreePaletteModel()
    let provider = WorktreePaletteDataProvider(
      cwd: dir.path, model: model, localization: LocalizationStore(language: .ja),
      worktreeTemplate: WorktreePathTemplate.defaultTemplate, openLists: .idle())
    var executed: [WorktreeDestination] = []
    model.onExecute = { destination, _ in executed.append(destination) }
    model.activate()
    provider.load()
    XCTAssertTrue(waitUntil(20) { model.hasLoadedOnce })
    XCTAssertEqual(model.items.map(\.action), [.open(.directory(path: dir.path))])
    XCTAssertNil(model.newBranchRules)
    XCTAssertNil(model.baseFacts)
    XCTAssertEqual(executed, [.directory(path: dir.path)], "一覧より前の ↵ を空振りさせない")
  }

  func testBaseFactsAndNewBranchRulesFollowTheRepository() throws {
    let repo = try makeRepository()
    XCTAssertTrue(run(["branch", "release"], cwd: repo).isSuccess)
    let template = "\(dir.path)/wt/{slug}"
    XCTAssertTrue(
      run(["worktree", "add", "-q", "-b", "issue/1", "\(dir.path)/wt/issue-1"], cwd: repo)
        .isSuccess)

    func facts(previous: String?) throws -> (WorktreeBaseFacts?, WorktreeNewBranchRules?) {
      let model = WorktreePaletteModel()
      let provider = WorktreePaletteDataProvider(
        cwd: repo, model: model, localization: LocalizationStore(language: .ja),
        worktreeTemplate: template, previousBase: previous, openLists: .idle())
      provider.load()
      XCTAssertTrue(waitUntil(20) { model.baseFacts != nil && model.newBranchRules != nil })
      return (model.baseFacts, model.newBranchRules)
    }

    let (known, rules) = try facts(previous: "release")
    XCTAssertEqual(known?.previous, "release")
    XCTAssertEqual(known?.current, "main", "今の worktree（cwd）のブランチ")
    XCTAssertEqual(known?.defaultBranch, "main", "origin が無ければ main へ落ちる")
    XCTAssertEqual(try facts(previous: "gone").0?.previous, nil, "列挙に無い前回は出さない")

    let r = try XCTUnwrap(rules)
    XCTAssertFalse(r.allows("release"), "ローカルブランチ")
    XCTAssertFalse(r.allows("issue/1"), "worktree で checkout 中のブランチ")
    XCTAssertFalse(r.allows("issue-1"), "作成先が既存の worktree")
    XCTAssertTrue(r.allows("feat/new"))
  }

  func testEnterBeforeTheGitListingLandsOpensTheCurrentWorktreeOnceItArrives() throws {
    let repo = try makeRepository()
    let model = WorktreePaletteModel()
    var executed: [WorktreeDestination] = []
    model.onExecute = { destination, _ in executed.append(destination) }
    let provider = WorktreePaletteDataProvider(
      cwd: repo, model: model, localization: LocalizationStore(language: .ja),
      worktreeTemplate: WorktreePathTemplate.defaultTemplate, openLists: .idle())

    provider.rebuild()
    XCTAssertFalse(model.hasLoadedOnce, "git の列挙の前は描かない")
    model.activate()
    XCTAssertEqual(executed, [], "↵ は預かられる")

    provider.load()
    XCTAssertTrue(waitUntil(20) { !executed.isEmpty })
    XCTAssertTrue(waitUntil(20) { provider.facts.remoteFetchLanded })
    XCTAssertEqual(executed, [.directory(path: repo)])
  }

  func testNameLandingOnAPrunableWorktreeBehindASymlinkIsNotCreatable() throws {
    let repo = try makeRepository()
    let real = dir.appendingPathComponent("real").path
    let link = dir.appendingPathComponent("link").path
    try FileManager.default.createDirectory(atPath: real, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real)
    XCTAssertTrue(
      run(["worktree", "add", "-q", "-b", "issue/1", "\(link)/issue-1"], cwd: repo).isSuccess)
    try FileManager.default.removeItem(atPath: "\(real)/issue-1")
    XCTAssertTrue(
      run(["worktree", "list", "--porcelain"], cwd: repo).stdoutText.contains("prunable"),
      "前提: 登録は残り、実体は消えている")

    let model = WorktreePaletteModel()
    let provider = WorktreePaletteDataProvider(
      cwd: repo, model: model, localization: LocalizationStore(language: .ja),
      worktreeTemplate: "\(link)/{slug}", openLists: .idle())
    provider.load()
    XCTAssertTrue(waitUntil(20) { model.newBranchRules != nil })

    let rules = try XCTUnwrap(model.newBranchRules)
    XCTAssertFalse(rules.allows("issue-1"), "作成先が実体の消えた登録と同じ場所")
    let volume = try dir.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
    XCTAssertEqual(rules.allows("Issue-1"), try XCTUnwrap(volume.volumeSupportsCaseSensitiveNames))
    XCTAssertTrue(rules.allows("feat/new"))
  }

  func testQuickCreateIsOmittedWhenTheTemplateDiscardsTheSlug() throws {
    let repo = try makeRepository()
    let model = WorktreePaletteModel()
    let provider = WorktreePaletteDataProvider(
      cwd: repo, model: model, localization: LocalizationStore(language: .ja),
      worktreeTemplate: "{repo_path}/{slug}/..", openLists: .idle())
    provider.load()
    XCTAssertTrue(waitUntil(20) { provider.facts.remoteFetchLanded })
    XCTAssertTrue(model.items.contains(where: \.isMain))
    XCTAssertNil(model.provisionalName)
    XCTAssertFalse(model.items.contains(where: \.isCreate))
  }

  func testRebaseOpensTheExistingWorktreeWithoutOfferingACurrentBase() throws {
    let repo = try makeRepository()
    let path = dir.appendingPathComponent("linked").path
    XCTAssertTrue(run(["worktree", "add", "-q", "-b", "topic", path], cwd: repo).isSuccess)
    XCTAssertTrue(run(["commit", "-q", "--allow-empty", "-m", "topic"], cwd: path).isSuccess)
    XCTAssertFalse(run(["rebase", "--exec", "false", "main"], cwd: path).isSuccess)
    let model = WorktreePaletteModel()
    let provider = WorktreePaletteDataProvider(
      cwd: path, model: model, localization: LocalizationStore(language: .ja),
      worktreeTemplate: WorktreePathTemplate.defaultTemplate, openLists: .idle())
    provider.load()
    XCTAssertTrue(waitUntil(20) { provider.facts.remoteFetchLanded })

    XCTAssertEqual(
      model.items.filter { $0.label == "topic" }.map(\.action), [.open(.directory(path: path))])
    XCTAssertNil(try XCTUnwrap(model.baseFacts).current)
    XCTAssertFalse(model.baseChoices.contains { $0.role == .current })
  }

  func testCurrentWorktreeRegisteredThroughASymlinkIsTheCurrentBase() throws {
    let repo = try makeRepository()
    let real = dir.appendingPathComponent("real").path
    let link = dir.appendingPathComponent("link").path
    try FileManager.default.createDirectory(atPath: real, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real)
    XCTAssertTrue(
      run(["worktree", "add", "-q", "-b", "feat", "\(real)/feat"], cwd: repo).isSuccess)
    try "\(link)/feat/.git\n".write(
      toFile: "\(repo)/.git/worktrees/feat/gitdir", atomically: true, encoding: .utf8)
    XCTAssertTrue(
      run(["worktree", "list", "--porcelain"], cwd: repo).stdoutText.contains(
        "worktree \(link)/feat\n"), "前提: 一覧は登録を symlink 経由のパスで返す")

    let model = WorktreePaletteModel()
    let provider = WorktreePaletteDataProvider(
      cwd: "\(real)/feat", model: model, localization: LocalizationStore(language: .ja),
      worktreeTemplate: WorktreePathTemplate.defaultTemplate, openLists: .idle())
    provider.load()
    XCTAssertTrue(waitUntil(20) { model.hasLoadedOnce })

    XCTAssertTrue(model.items.contains { $0.destination == .directory(path: "\(link)/feat") })
    XCTAssertEqual(model.baseFacts?.current, "feat", "ベースの「現在」はその worktree のブランチ")
  }

  func testAmbiguousRegistrationHasOneUnverifiedCleanRow() throws {
    let repo = try makeRepository()
    let path = dir.appendingPathComponent("linked").path
    XCTAssertTrue(run(["worktree", "add", "-q", "-b", "topic", path], cwd: repo).isSuccess)
    let gitDir = try XCTUnwrap(GitWorktreeOperationProbe.gitDir(worktreeAt: path))
    try FileManager.default.copyItem(atPath: gitDir, toPath: gitDir + "-duplicate")
    try FileManager.default.removeItem(atPath: path)
    let model = WorktreePaletteModel()
    let provider = WorktreePaletteDataProvider(
      cwd: repo, model: model, localization: LocalizationStore(language: .ja),
      worktreeTemplate: WorktreePathTemplate.defaultTemplate, openLists: .idle())
    provider.load()
    XCTAssertTrue(
      waitUntil(20) { model.classification?.contains { $0.id == path && $0.isReady } == true })
    XCTAssertEqual(provider.facts.worktrees.filter { $0.path == path }.count, 2)
    let rows = try XCTUnwrap(model.classification).filter { $0.id == path }
    XCTAssertEqual(rows.count, 1)
    let row = try XCTUnwrap(rows.first)
    XCTAssertEqual(row.group, .caution)
    XCTAssertTrue(row.vocabulary.contains(.prunable))
    XCTAssertTrue(row.vocabulary.contains(.unverified))
  }

  private func makeRepository() throws -> String {
    let repo = dir.appendingPathComponent("repo")
    try TempGitRepo.place(at: repo)
    return repo.path
  }

  @discardableResult
  private func run(_ args: [String], cwd: String) -> GitRunner.Output {
    GitRunner.shared.runSync(args, cwd: cwd)
  }
}
