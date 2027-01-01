import OrbeTestSupport
import XCTest

@testable import Orbe

final class GitWorktreeQueueingTests: OrbeTestCase {
  @MainActor
  func testQueuedCreationsRecheckTheDestinationAfterThePreviousCreation() throws {
    let fixture = try TempGitRepo()
    let repo = try fixture.open()
    let target = repo.root + "/feat-x"
    try FileManager.default.createDirectory(atPath: target, withIntermediateDirectories: false)

    var results: [GitFailure?] = []
    for branch in ["feat/x", "feat-x"] {
      repo.addWorktree(
        path: "./feat-x", base: "main", newBranch: GitNewBranch(name: branch, tracksBase: false),
        mainWorktree: repo.root
      ) { results.append($0) }
    }
    let worktrees = try gitResult { repo.worktrees(completion: $0) }

    XCTAssertEqual(results, [nil, .worktreePathOccupied(path: target, branch: "feat/x")])
    XCTAssertEqual(worktrees.first { $0.path == target }?.checkedOutBranch, "feat/x")
    XCTAssertFalse(fixture.git(["show-ref", "--verify", "--quiet", "refs/heads/feat-x"]).isSuccess)
  }

  @MainActor
  func testLostRegistrationBlocksAddAndExcludeAtARelativePath() throws {
    let fixture = try TempGitRepo()
    let repo = try fixture.open()
    let target = repo.root + "/registered"
    XCTAssertTrue(fixture.git(["worktree", "add", "-q", "--detach", target, "main"]).isSuccess)
    try FileManager.default.removeItem(atPath: target)
    let exclude = repo.commonDir + "/info/exclude"
    let before = FileManager.default.contents(atPath: exclude)
    let trace = fixture.root + "-trace"
    TestEnvironment.set(["GIT_TRACE": trace])

    let failure = try gitResult {
      repo.addWorktree(
        path: "sub/../registered", base: "main",
        newBranch: GitNewBranch(name: "other", tracksBase: false), mainWorktree: repo.root,
        completion: $0)
    }

    XCTAssertEqual(failure, .worktreePathOccupied(path: target, branch: nil))
    XCTAssertFalse(FileManager.default.fileExists(atPath: target))
    XCTAssertEqual(FileManager.default.contents(atPath: exclude), before)
    let commands = try String(contentsOfFile: trace, encoding: .utf8)
    XCTAssertTrue(commands.contains("worktree list"))
    XCTAssertFalse(commands.contains("worktree add"))
    XCTAssertFalse(commands.contains("check-ignore"))
  }

  @MainActor
  func testARemovalIsCheckedAfterTheCreationBeforeItEnds() throws {
    let fixture = try GitHangFixture()
    try fixture.installHook("post-checkout", body: fixture.waitingBody)
    let repo = try XCTUnwrap(
      try gitResult { GitRepo.open(cwd: fixture.root, completion: $0) }.repo)
    let removed = fixture.dir.appendingPathComponent("removed").path
    XCTAssertTrue(fixture.git(["worktree", "add", "--no-checkout", "-q", removed]).isSuccess)
    var events: [String] = []
    repo.addWorktree(
      path: fixture.worktreePath, base: "main",
      newBranch: GitNewBranch(name: "created", tracksBase: false), mainWorktree: fixture.root
    ) { events.append($0 == nil ? "created" : "failed") }
    XCTAssertTrue(fixture.pumpUntilHung())
    repo.removeWorktree(
      path: removed,
      unless: { (_: GitWorktreeQueue.Lease, verdict: @escaping (Never?) -> Void) in
        events.append("checked")
        verdict(nil)
      },
      completion: { (_: GitWorktreeRemoval<Never>) in events.append("removed") })
    for path in [fixture.worktreePath, removed] {
      XCTAssertTrue(GitWorktreeQueue.isBusy(repo.worktreeQueueKey, at: path), path)
    }
    XCTAssertTrue(holds(for: 0.2) { events.isEmpty })
    fixture.release()
    pumpMain(until: { events.count == 3 })
    XCTAssertEqual(events.last, "removed")
    XCTAssertFalse(FileManager.default.fileExists(atPath: removed))
  }

  @MainActor
  func testACancelledCreationLeavesNothingAfterDiscarding() throws {
    let fixture = try GitHangFixture()
    try fixture.installHook("post-checkout", body: fixture.waitingBody)
    let repo = try XCTUnwrap(
      try gitResult { GitRepo.open(cwd: fixture.root, completion: $0) }.repo)
    let handle = GitRunner.Handle()
    let mark = GitCreationMark(creator: "test")
    var failure: GitMarkedWorktreeFailure<Never>?
    repo.addWorktree(
      GitMarkedWorktree(
        path: fixture.worktreePath, branch: "created", commit: "main", mainWorktree: fixture.root,
        mark: mark),
      handle: handle
    ) { failure = $0 }
    XCTAssertTrue(fixture.pumpUntilHung())
    handle.cancel()
    pumpMain(until: { failure != nil })
    XCTAssertEqual(failure, .cancelled)
    XCTAssertEqual(
      try gitResult {
        repo.discardWorktree(
          path: fixture.worktreePath, mark: mark, gitHasWritten: false, completion: $0)
      }, .discarded)
    XCTAssertEqual(GitWorktreeCondition(ofWorktreeAt: fixture.worktreePath), .missing)
  }

  @MainActor
  func testDiscardingWaitsForItsTurn() throws {
    let fixture = try TempGitRepo()
    let repo = try fixture.open()
    let path = fixture.root + "-wt"
    let mark = GitCreationMark(creator: "test")
    XCTAssertNil(
      try gitResult {
        repo.addWorktree(
          GitMarkedWorktree(
            path: path, branch: "made", commit: "main", mainWorktree: fixture.root, mark: mark),
          handle: .init(), completion: $0)
      })
    var leave: (() -> Void)?
    GitWorktreeQueue.enter(repo.worktreeQueueKey, handle: .init()) { _, done in leave = done }
    var result: GitWorktreeDiscard?
    repo.discardWorktree(path: path, mark: mark, gitHasWritten: false) { result = $0 }
    XCTAssertTrue(
      GitWorktreeQueue.isBusy(repo.worktreeQueueKey, at: path), "番を待つ間も、消す worktree は使用中")
    XCTAssertTrue(
      holds(for: 0.5) { result == nil && GitWorktreeCondition(ofWorktreeAt: path) == .intact })
    try XCTUnwrap(leave)()
    pumpMain(until: { result != nil }, timeout: 20)
    XCTAssertEqual(result, .discarded)
    XCTAssertFalse(FileManager.default.fileExists(atPath: path))
  }

  @MainActor
  func testTheNextTurnComesAfterTheWorktreeIsRemoved() throws {
    let fixture = try TempGitRepo()
    let repo = try fixture.open()
    let path = fixture.addWorktree("wt", branch: "topic")
    for index in 0..<200 { try fixture.write("file-\(index)", "", in: path + "/files") }
    repo.removeWorktree(
      path: path,
      unless: { (_: GitWorktreeQueue.Lease, verdict: @escaping (Never?) -> Void) in verdict(nil) },
      completion: { (_: GitWorktreeRemoval<Never>) in })
    var isLeft: Bool?
    GitWorktreeQueue.enter(repo.worktreeQueueKey, handle: .init()) { _, leave in
      isLeft = FileManager.default.fileExists(atPath: path)
      leave()
    }
    pumpMain(until: { isLeft != nil }, timeout: 20)
    XCTAssertEqual(isLeft, false)
  }

  @MainActor
  func testWorktreesListingWaitsForExclusiveTurnAndCancellingReturnsAtOnce() throws {
    let fixture = try TempGitRepo()
    let repo = try fixture.open()
    _ = fixture.addWorktree("linked", branch: "topic")

    var leave: (() -> Void)?
    GitWorktreeQueue.enter(repo.worktreeQueueKey, handle: .init()) { _, done in leave = done }
    var fetched: [GitWorktree]?
    repo.worktrees { fetched = $0 }
    let cancelledHandle = GitRunner.Handle()
    var cancelled: [GitWorktree]?
    repo.worktrees(handle: cancelledHandle) { cancelled = $0 }
    var collisionFinished = false
    repo.checkWorktreeDestination(at: repo.root, handle: cancelledHandle) { result in
      XCTAssertEqual(result, .failure(.reason("worktree listing cancelled")))
      collisionFinished = true
    }
    XCTAssertTrue(holds(for: 0.2) { fetched == nil && cancelled == nil && !collisionFinished })

    cancelledHandle.cancel()
    pumpMain(until: { cancelled != nil && collisionFinished }, timeout: 10, "待機中の読み取りの中断")
    XCTAssertEqual(cancelled, [])
    XCTAssertTrue(collisionFinished)
    XCTAssertNil(fetched, "他の一覧取得は引き続き排他ターンを待つ")

    try XCTUnwrap(leave)()
    pumpMain(until: { fetched != nil }, timeout: 10)
    XCTAssertEqual(fetched?.count, 2)
  }

  @MainActor
  func testLostWorktreeFindingsWaitForExclusiveTurn() throws {
    let fixture = try TempGitRepo()
    try fixture.addSubmodule("lib")
    let path = fixture.addWorktree("wt", branch: "topic")
    let identity = ["-c", "user.email=t@example.com", "-c", "user.name=t"]
    XCTAssertTrue(
      fixture.git(
        ["-c", "protocol.file.allow=always", "submodule", "update", "--init", "-q"], in: path
      ).isSuccess)
    XCTAssertTrue(
      fixture.git(identity + ["commit", "-q", "--allow-empty", "-m", "sub"], in: path + "/lib")
        .isSuccess)
    XCTAssertTrue(fixture.git(["checkout", "-q", "--detach"], in: path).isSuccess)
    XCTAssertTrue(
      fixture.git(["commit", "-q", "--allow-empty", "-m", "orphan"], in: path).isSuccess)
    try FileManager.default.removeItem(atPath: path)

    let repo = try fixture.open()
    var leave: (() -> Void)?
    GitWorktreeQueue.enter(repo.worktreeQueueKey, handle: .init()) { _, done in leave = done }
    var unreferenced: Int?
    var submodule: Int?
    repo.unreferencedCommitCount(at: path) { unreferenced = $0 }
    repo.unpushedSubmoduleCommitCount(at: path) { submodule = $0 }
    XCTAssertTrue(
      holds(for: 0.2) { unreferenced == nil && submodule == nil },
      "排他ターン中は欠損 worktree の管理フォルダ走査が待機する")

    try XCTUnwrap(leave)()
    pumpMain(until: { unreferenced != nil && submodule != nil }, timeout: 10)
    XCTAssertEqual(unreferenced, 1)
    XCTAssertEqual(submodule, 1)
  }

  @MainActor
  func testMainWorktreeMatchesListingAcrossRepositoryLayouts() throws {
    let fixture = try TempGitRepo()
    try fixture.addSubmodule("lib")
    let repo = try fixture.open()
    let linkedPath = fixture.addWorktree("linked", branch: "topic")
    let linkedRepo = try XCTUnwrap(
      try gitResult { GitRepo.open(cwd: linkedPath, completion: $0) }.repo)
    let barePath = fixture.addOrigin()
    let bareRepo = try XCTUnwrap(
      try gitResult { GitRepo.open(mainWorktree: barePath, completion: $0) })
    let bareLinkedPath = fixture.dir.appendingPathComponent("bare-wt").path
    XCTAssertTrue(
      fixture.git(["worktree", "add", "-q", bareLinkedPath, "main"], in: barePath).isSuccess)
    let bareLinkedRepo = try XCTUnwrap(
      try gitResult { GitRepo.open(cwd: bareLinkedPath, completion: $0) }.repo)

    let bareDotParent = fixture.dir.appendingPathComponent("bare-dotgit").path
    let bareDotGit = (bareDotParent as NSString).appendingPathComponent(".git")
    try FileManager.default.createDirectory(
      atPath: bareDotParent, withIntermediateDirectories: true)
    XCTAssertTrue(fixture.git(["init", "-q", "--bare", bareDotGit]).isSuccess)
    let bareDotRepo = try XCTUnwrap(
      try gitResult { GitRepo.open(mainWorktree: bareDotParent, completion: $0) })

    let sepWork = fixture.dir.appendingPathComponent("sep-work").path
    let sepGitDir = fixture.dir.appendingPathComponent("sep-gitdir").path
    XCTAssertTrue(
      fixture.git(["init", "-q", "-b", "main", "--separate-git-dir=\(sepGitDir)", sepWork])
        .isSuccess)
    XCTAssertTrue(
      fixture.git(
        [
          "-c", "user.email=t@example.com", "-c", "user.name=t", "commit", "-q", "--allow-empty",
          "-m", "init",
        ], in: sepWork
      ).isSuccess)
    let sepRepo = try XCTUnwrap(try gitResult { GitRepo.open(cwd: sepWork, completion: $0) }.repo)
    let sepLinked = fixture.dir.appendingPathComponent("sep-linked").path
    XCTAssertTrue(
      fixture.git(["worktree", "add", "-q", "-b", "side", sepLinked], in: sepWork).isSuccess)
    let sepLinkedRepo = try XCTUnwrap(
      try gitResult { GitRepo.open(cwd: sepLinked, completion: $0) }.repo)
    let subRepo = try XCTUnwrap(
      try gitResult { GitRepo.open(cwd: fixture.root + "/lib", completion: $0) }.repo)

    for (label, candidate) in [
      ("通常", repo), ("linked", linkedRepo), ("bare", bareRepo), ("bare-linked", bareLinkedRepo),
      ("末尾 .git bare", bareDotRepo), ("separate-git-dir", sepRepo),
      ("separate-git-dir linked", sepLinkedRepo), ("submodule", subRepo),
    ] {
      try assertMainWorktreeMatchesListing(of: candidate, label: label)
    }
  }

  @MainActor
  func testHoldingLeaseDoesNotDependOnLiveSymlinkResolution() throws {
    let fixture = try TempGitRepo()
    let otherDir = fixture.dir.appendingPathComponent("other-target").path
    try FileManager.default.createDirectory(atPath: otherDir, withIntermediateDirectories: true)
    let linkPath = fixture.dir.appendingPathComponent("repo-link").path
    try FileManager.default.createSymbolicLink(atPath: linkPath, withDestinationPath: fixture.root)
    let repo = try XCTUnwrap(try gitResult { GitRepo.open(cwd: linkPath, completion: $0) }.repo)

    var reentered = false
    var listed: [GitWorktree]?
    var discarded: GitWorktreeDiscard?
    GitWorktreeQueue.enter(repo.worktreeQueueKey) { lease, leave in
      guard let lease else { return leave() }
      try? FileManager.default.removeItem(atPath: linkPath)
      GitWorktreeQueue.enter(repo.worktreeQueueKey, holding: lease) { nestedLease, nestedLeave in
        reentered = nestedLease != nil
        nestedLeave()
      }
      try? FileManager.default.createSymbolicLink(atPath: linkPath, withDestinationPath: otherDir)
      repo.worktrees(holding: lease) { worktrees in
        listed = worktrees
        repo.discardWorktree(
          path: fixture.dir.appendingPathComponent("missing-wt").path,
          mark: GitCreationMark(creator: "test"), gitHasWritten: false, holding: lease
        ) { result in
          discarded = result
          leave()
        }
      }
    }
    pumpMain(until: { listed != nil && discarded != nil }, timeout: 10)
    XCTAssertTrue(reentered)
    XCTAssertEqual(discarded, .discarded)
  }

  @MainActor
  private func assertMainWorktreeMatchesListing(
    of repo: GitRepo, label: String, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let listed = try gitResult(file: file, line: line) { repo.worktrees(completion: $0) }
    let expected = try XCTUnwrap(listed.first(where: \.isMain)?.path, label, file: file, line: line)
    XCTAssertEqual(repo.mainWorktree, expected, label, file: file, line: line)
    let reopened = try gitResult(file: file, line: line) {
      GitRepo.open(mainWorktree: repo.mainWorktree, completion: $0)
    }
    XCTAssertNotNil(reopened, "\(label): mainWorktree から開き直せる", file: file, line: line)
  }
}
