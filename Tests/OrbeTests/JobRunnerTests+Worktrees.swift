import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 実行の専用の git worktree（作業場）を作り、終わった後に片付けること。使い捨てのリポジトリと、本物の git で動かす。
///
/// 壊れると何が起きるか: 使用者の作業中のファイルが、ジョブに書き換えられる。片付けで、ほかに残っていない変更やコミットが消える。
/// 作りかけや消しかけの worktree が残り、溜まり続ける。
extension JobRunnerTests {
  nonisolated static func location(_ cleanup: String = "removeOnSuccess", base: String? = "main")
    -> JobFields
  {
    let location: JobFields = ["kind": "worktree", "cleanup": cleanup]
    return ["location": location.merging(base.map { ["base": $0] } ?? [:]) { $1 }]
  }

  /// ワークスペースのフォルダをリポジトリにして、ジョブを動かせるようにする。
  func openRepository(now: @escaping () -> Date = { Date() }) throws -> TempGitRepo {
    let repo = try TempGitRepo()
    folders[Self.workspace] = repo.root
    openRunner(now: now)
    return repo
  }

  func worktree(of run: UUID) throws -> JobWorktree {
    try XCTUnwrap(runner.store.worktree(of: run), "作業場の記録が無い")
  }

  /// 実行が終わり、作業場の片付けが済むまで待って返す。
  func settledWorktree(
    of run: UUID, file: StaticString = #filePath, line: UInt = #line
  ) throws -> JobWorktree {
    _ = try ended(run, file: file, line: line)
    pumpMain(
      until: { (try? runner.store.worktree(of: run))?.state.isSettled == true }, timeout: 20,
      "作業場の片付けが済まない", file: file, line: line)
    return try worktree(of: run)
  }

  func assertRemoved(
    _ worktree: JobWorktree, from repo: TempGitRepo, file: StaticString = #filePath,
    line: UInt = #line
  ) {
    XCTAssertEqual(worktree.state, .removed, worktree.note ?? "", file: file, line: line)
    XCTAssertFalse(FileManager.default.fileExists(atPath: worktree.path), file: file, line: line)
    XCTAssertFalse(
      repo.git(["worktree", "list", "--porcelain"]).stdoutText.contains(worktree.path), "登録が残っている",
      file: file, line: line)
  }

  func hasBranch(_ branch: String, in repo: TempGitRepo) -> Bool {
    repo.git(["rev-parse", "--verify", "--quiet", "refs/heads/\(branch)"]).isSuccess
  }

  // MARK: - 作る

  /// ジョブは、もとにするコミットから作った作業場で動く。ワークスペースの作業中の変更は、見えず、変わらない。
  func testAWorktreeJobLeavesTheWorkspaceUntouched() throws {
    let repo = try openRepository()
    try repo.write("sub/b.txt", "b\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "sub"]).isSuccess)
    folders[Self.workspace] = repo.root + "/sub"
    try repo.write("a.txt", "staged\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    try repo.write("a.txt", "unstaged\n")
    try repo.write("untracked.txt", "u\n")
    let state = {
      [
        ["status", "--porcelain"], ["rev-parse", "HEAD"], ["diff"], ["diff", "--cached"],
        ["branch"],
      ]
      .map { repo.git($0).stdoutText } + [try String(contentsOfFile: repo.root + "/a.txt")]
    }
    let before = try state()
    try register(
      "job", Self.location(),
      steps: [
        Self.shell("a", "cat ../a.txt b.txt; ls ..; echo x > new.txt; rm new.txt; pwd"),
        Self.shell("b", "pwd", ["dependsOn": ["a"]]),
      ])

    let id = try start("job")
    let worktree = try settledWorktree(of: id)

    let run = try stored(id)
    XCTAssertEqual(run.status, .succeeded, "\(run.steps)")
    XCTAssertEqual(run.directory, worktree.path + "/sub")
    XCTAssertEqual(run.result("a")?.output, "one\nb\na.txt\nsub\n\(worktree.path)/sub")
    XCTAssertEqual(run.result("b")?.output, worktree.path + "/sub")
    assertRemoved(worktree, from: repo)
    XCTAssertFalse(hasBranch(worktree.branch, in: repo))
    XCTAssertEqual(try state(), before)
  }

  /// リモートのブランチは、fetch してから使う。fetch できなければ、手元の内容で作り、覚え書きに残す。
  func testARemoteBaseIsFetchedFirst() throws {
    let repo = try openRepository()
    let bare = repo.addOrigin()
    try repo.advanceOrigin(writing: "new.txt", "new\n")
    try register(
      "job", Self.location("keep", base: "origin/main"), steps: [Self.shell("a", "cat new.txt")])

    let first = try start("job")
    XCTAssertNil(try settledWorktree(of: first).note)
    XCTAssertEqual(try stored(first).result("a")?.output, "new")

    try FileManager.default.moveItem(atPath: bare, toPath: bare + "-gone")
    let second = try start("job")
    let note = try XCTUnwrap(settledWorktree(of: second).note)
    XCTAssertTrue(note.hasPrefix("could not fetch origin/main: "), note)
    XCTAssertEqual(try stored(second).status, .succeeded)
  }

  func testARemoteWithoutAnAddressDoesNotHideTheOthers() throws {
    let repo = try openRepository()
    repo.addOrigin()
    let config = TestScratch.caseDir.appendingPathComponent("global").path
    try "[remote \"upstream\"]\n\tprune = true\n".write(
      toFile: config, atomically: true, encoding: .utf8)
    TestEnvironment.set(["GIT_CONFIG_GLOBAL": config])
    try repo.advanceOrigin(writing: "new.txt", "new\n")
    try register("job", Self.location(base: "origin/main"), steps: [Self.shell("a", "cat new.txt")])
    let id = try start("job")
    XCTAssertNil(try settledWorktree(of: id).note)
    XCTAssertEqual(try stored(id).result("a")?.output, "new")
  }

  /// 作れなければ、何も残さず、直し方の分かる理由で失敗する。やり直すと、もう一度作る。
  func testAJobFailsWithAReasonWhenItsWorktreeCannotBeMade() throws {
    let repo = try openRepository()
    var last = UUID()
    func fail(_ fields: JobFields) throws -> String {
      try register("job", fields, steps: [Self.shell("a", "echo ran")])
      last = try start("job")
      let run = try ended(last)
      XCTAssertEqual(run.status, .failed)
      XCTAssertNil(try runner.store.worktree(of: last))
      return run.steps["a"]?.reason ?? ""
    }
    XCTAssertEqual(try fail(Self.location(base: "gone")), "unknown base \"gone\"")
    XCTAssertEqual(try fail(Self.location(base: "origin/main")), "unknown base \"origin/main\"")
    XCTAssertTrue(repo.git(["branch", "-m", "trunk"]).isSuccess)
    XCTAssertEqual(
      try fail(Self.location(base: nil)),
      "the default branch of the repository is unknown; set base in location")
    XCTAssertTrue(repo.git(["branch", "-m", "main"]).isSuccess)

    try repo.write("sub/b.txt", "b\n")
    folders[Self.workspace] = repo.root + "/sub"
    XCTAssertEqual(
      try fail(Self.location()), "commit \(repo.head()) has no folder \"sub\"")

    let plain = TestScratch.caseDir.appendingPathComponent("plain")
    try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
    folders[Self.workspace] = plain.path
    XCTAssertEqual(
      try fail(Self.location()),
      "the workspace folder is not in a git working tree: \(plain.path)")
    XCTAssertEqual(
      repo.git(["worktree", "list", "--porcelain"]).stdoutText.components(separatedBy: "worktree ")
        .count, 2, "main だけが残っている")
    XCTAssertEqual(repo.git(["branch", "--format=%(refname:short)"]).stdoutText, "main\n")

    folders[Self.workspace] = repo.root
    _ = try runner.rerun(last)
    XCTAssertEqual(try settledWorktree(of: last).state, .removed)
    XCTAssertEqual(try stored(last).status, .succeeded)
  }

  /// 同時に始まったステップは、1 つの作業場を待って使う。
  func testStepsStartingTogetherShareOneWorktree() throws {
    let repo = try openRepository()
    try register(
      "job", Self.location(),
      steps: ["a", "b", "c"].map { Self.shell($0, "pwd") })
    let run = try start("job")
    let worktree = try settledWorktree(of: run)
    XCTAssertEqual(
      Set(try stored(run).steps.values.map { $0.state.result?.output }), [worktree.path])
    assertRemoved(worktree, from: repo)
  }

  // MARK: - 残す

  /// 終わり方と方針で、残すかが決まる。
  func testTheCleanupDecidesWhatIsKept() throws {
    let repo = try openRepository()
    struct Case {
      let cleanup: String
      let script: String
      /// 残す理由。消すなら nil。
      let reason: String?
    }
    let detachedCommit = "git checkout -q --detach && git commit -q --allow-empty -m x"
    let cases = [
      Case(cleanup: "removeOnSuccess", script: "true", reason: nil),
      Case(cleanup: "removeOnSuccess", script: "false", reason: "the run failed"),
      Case(cleanup: "removeAlways", script: "false", reason: nil),
      Case(cleanup: "removeAlways", script: "echo x > a.txt; echo x > b.txt", reason: nil),
      Case(cleanup: "removeOnSuccess", script: "echo x > a.txt", reason: "1 uncommitted file"),
      Case(cleanup: "removeOnSuccess", script: "echo x > b.txt", reason: "1 untracked file"),
      Case(
        cleanup: "removeAlways", script: detachedCommit,
        reason: "1 commit on no branch, tag or remote"),
    ]
    for test in cases {
      try register("job", Self.location(test.cleanup), steps: [Self.shell("a", test.script)])
      let worktree = try settledWorktree(of: start("job"))
      guard let reason = test.reason else {
        assertRemoved(worktree, from: repo)
        XCTAssertFalse(hasBranch(worktree.branch, in: repo), test.script)
        continue
      }
      XCTAssertEqual(worktree.state, .kept, test.script)
      XCTAssertEqual(worktree.reason, reason)
      XCTAssertEqual(GitWorktreeCondition(ofWorktreeAt: worktree.path), .intact)
    }
    try register("job", Self.location("keep"), steps: [Self.shell("a", "true")])
    let worktree = try settledWorktree(of: start("job"))
    XCTAssertEqual(worktree.state, .kept)
    XCTAssertNil(worktree.note)
  }

  /// 積んだコミットは、作業場を消しても、ブランチに残る。
  func testCommitsOutliveTheWorktreeOnTheirBranches() throws {
    let repo = try openRepository()
    let commit = "git commit -q --allow-empty -m x"
    try register(
      "job", Self.location(),
      steps: [Self.shell("a", "\(commit) && git checkout -q -b mine && \(commit)")])
    let worktree = try settledWorktree(of: start("job"))
    assertRemoved(worktree, from: repo)
    XCTAssertEqual(worktree.note, "branch \(worktree.branch) is left with 1 commit")
    XCTAssertTrue(hasBranch(worktree.branch, in: repo))
    XCTAssertTrue(hasBranch("mine", in: repo))
  }

  /// タブか未保存の文書が中にあれば、どの方針でも残す。
  func testAWorktreeInUseIsKept() throws {
    _ = try openRepository()
    let uses: [(String, (String) -> WorktreeUsage)] = [
      (
        "a tab is open in it: ",
        {
          WorktreeUsage(tabs: [
            WorktreeTabSnapshot(cwd: $0, title: "", agentState: nil, isActive: false)
          ])
        }
      ),
      ("a document in it has unsaved changes: ", { WorktreeUsage(unsavedDocuments: [$0]) }),
    ]
    for (index, (reason, usage)) in uses.enumerated() {
      windowUsage = WorktreeUsage()
      let gate = try CommandGate("gate-\(index)")
      try register("job", Self.location("removeAlways"), steps: [Self.shell("a", gate.wait)])
      let id = try start("job")
      pumpMain(until: { runner.runs[id]?.directory != nil })
      let path = try worktree(of: id).path
      windowUsage = usage(path + "/x")
      try gate.open()
      let worktree = try settledWorktree(of: id)
      XCTAssertEqual(worktree.state, .kept)
      XCTAssertEqual(worktree.reason, reason + path + "/x")
    }
  }

  // MARK: - やり直し

  /// 残した作業場で、前のファイルを使って続け、成功すれば消す。
  func testARerunContinuesInTheKeptWorktree() throws {
    let repo = try openRepository()
    try register(
      "job", Self.location("removeOnSuccess"),
      steps: [
        Self.shell("a", "echo made > made.txt"),
        Self.shell(
          "b", "cat made.txt && test -e '\(path("fixed"))' && rm made.txt", ["dependsOn": ["a"]]),
      ])
    let id = try start("job")
    let kept = try settledWorktree(of: id)
    XCTAssertEqual(kept.reason, "the run failed")

    try "".write(toFile: path("fixed"), atomically: true, encoding: .utf8)
    _ = try runner.rerun(id)
    let removed = try settledWorktree(of: id)
    XCTAssertEqual(try stored(id).result("b")?.output, "made")
    XCTAssertEqual(removed.path, kept.path)
    assertRemoved(removed, from: repo)

    for operation in [
      { _ = try self.runner.rerun(id, from: ["b"]) },
      { _ = try self.runner.rerun(id, from: ["a"]) },
    ] {
      XCTAssertThrowsError(try operation()) {
        XCTAssertEqual(
          ($0 as? JobOperationError)?.reason,
          "the worktree of the run no longer exists; start a new run")
      }
    }
  }

  /// 強制正常で成功に変わった実行の作業場も、消してよいか判断し直す。
  func testForcingSuccessRemovesTheKeptWorktree() throws {
    let repo = try openRepository()
    try register("job", Self.location(), steps: [Self.shell("a", "false")])
    let id = try start("job")
    XCTAssertEqual(try settledWorktree(of: id).state, .kept)
    _ = try runner.forceSucceed(StepAddress(run: id, step: "a"))
    assertRemoved(try settledWorktree(of: id), from: repo)

    let gone = try start("job")
    let worktree = try settledWorktree(of: gone)
    XCTAssertTrue(repo.git(["worktree", "remove", worktree.path]).isSuccess)
    XCTAssertThrowsError(try runner.forceSucceed(StepAddress(run: gone, step: "a")))
  }

  // MARK: - 呼んだジョブ

  /// 場所を指定しないジョブは、呼んだ側の作業場で動く。作業場は、それを作った実行が終わるまで残る。
  func testACalledJobWorksInTheWorktreeOfItsCaller() throws {
    let repo = try openRepository()
    let gate = try CommandGate()
    try register("inner", steps: [Self.shell("i", "pwd; echo x > x")])
    try register(
      "middle", Self.location(),
      steps: [
        Self.subjob("s", "inner"), Self.shell("m", "cat x; rm x", ["dependsOn": ["s"]]),
      ])
    try register(
      "outer",
      steps: [Self.subjob("s", "middle"), Self.shell("o", gate.wait, ["dependsOn": ["s"]])])
    let outer = try start("outer")
    pumpMain(until: { runner.runs[outer]?.steps["o"]?.status == .running }, timeout: 20)
    let middle = try XCTUnwrap(runner.runs[outer]?.steps["s"]?.calledRun)
    let worktree = try settledWorktree(of: middle)
    assertRemoved(worktree, from: repo)
    XCTAssertNil(try runner.store.worktree(of: outer))
    let inner = try XCTUnwrap(stored(middle).steps["s"]?.calledRun)
    XCTAssertEqual(try stored(inner).directory, worktree.path)
    XCTAssertEqual(try stored(middle).status, .succeeded)
    try gate.open()
    XCTAssertEqual(try ended(outer).status, .succeeded)
  }

  /// 呼んだ側をやり直すと、呼ばれた実行は、残した作業場で続く。呼んだ側が番を待つ間も、作業場を片付けない。
  func testRerunningTheCallerContinuesInTheWorktreeOfTheCalledRun() throws {
    let repo = try openRepository()
    let port: JobFields = ["resources": ["port"]]
    try register(
      "called", Self.location(),
      steps: [Self.shell("c", "echo made >> made.txt; test -e '\(path("fixed"))' && rm made.txt")])
    try register("caller", port, steps: [Self.subjob("s", "called")])
    let caller = try start("caller")
    XCTAssertEqual(try ended(caller).status, .failed)
    let called = try XCTUnwrap(stored(caller).steps["s"]?.calledRun)
    let kept = try settledWorktree(of: called)
    XCTAssertEqual(kept.reason, "the run failed")

    let gate = try CommandGate()
    try register("blocker", port, steps: [Self.shell("b", gate.wait)])
    _ = try start("blocker")
    try "".write(toFile: path("fixed"), atomically: true, encoding: .utf8)
    _ = try runner.rerun(caller)
    XCTAssertEqual(runner.runs[caller]?.status, .queued, "前提: 番を待っている")
    XCTAssertTrue(holds(for: 0.5) { (try? worktree(of: called))?.state == .ready })
    try gate.open()

    XCTAssertEqual(try ended(caller).status, .succeeded)
    let removed = try settledWorktree(of: called)
    XCTAssertEqual(removed.path, kept.path)
    assertRemoved(removed, from: repo)
  }

  /// 呼ばれた実行の作業場が無ければ、呼んだ側のやり直しを、直し方を示して拒否する。
  func testRerunningTheCallerIsRefusedWithoutTheWorktreeOfTheCalledRun() throws {
    let repo = try openRepository()
    try register("called", Self.location("removeAlways"), steps: [Self.shell("c", "false")])
    try register("caller", steps: [Self.subjob("s", "called")])
    let caller = try start("caller")
    XCTAssertEqual(try ended(caller).status, .failed)
    let called = try XCTUnwrap(stored(caller).steps["s"]?.calledRun)
    assertRemoved(try settledWorktree(of: called), from: repo)

    XCTAssertThrowsError(try runner.rerun(caller)) {
      XCTAssertEqual(
        ($0 as? JobOperationError)?.reason,
        "the worktree of the run no longer exists; rerun from step \"s\"")
    }
    XCTAssertEqual(try stored(caller).status, .failed)
    _ = try runner.rerun(caller, from: ["s"])
    XCTAssertNotEqual(try ended(caller).steps["s"]?.calledRun, called, "新しい実行を呼ぶ")
  }
}
