import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobRunnerTests {
  private struct EndingRun {
    let id: UUID
    let path: String
    let fixture: GitHangFixture

    func awaitInspection() {
      pumpMain(
        until: { FileManager.default.fileExists(atPath: fixture.started) }, timeout: 20,
        "作業場の確認が始まらない")
    }
  }

  private func endRunPausingInspection(
    _ script: String = "true", usage: (String) -> WorktreeUsage = { _ in WorktreeUsage() }
  ) throws -> EndingRun {
    let fixture = try GitHangFixture()
    folders[Self.workspace] = fixture.root
    openRunner()
    let gate = try CommandGate()
    try register(
      "job", Self.location("removeAlways"), steps: [Self.shell("a", "\(gate.wait); \(script)")])
    let id = try start("job")
    pumpMain(until: { runner.runs[id]?.directory != nil }, timeout: 20)
    let monitor = try fixture.installScript("fsmonitor.sh", body: fixture.waitingBody + "\nexit 1")
    XCTAssertTrue(fixture.git(["config", "core.fsmonitor", monitor]).isSuccess)
    let path = try worktree(of: id).path
    windowUsage = usage(path)
    try gate.open()
    return EndingRun(id: id, path: path, fixture: fixture)
  }

  func testAWorktreeInUseWhenItsCheckStartsIsKept() throws {
    let run = try endRunPausingInspection { WorktreeUsage(unsavedDocuments: [$0 + "/a.txt"]) }
    _ = try ended(run.id)
    pumpMain(
      until: {
        (try? worktree(of: run.id))?.state.isSettled == true
          || FileManager.default.fileExists(atPath: run.fixture.started)
      }, timeout: 20)
    windowUsage = WorktreeUsage()
    run.fixture.release()
    let kept = try settledWorktree(of: run.id)
    XCTAssertEqual(kept.state, .kept)
    XCTAssertEqual(kept.reason, "a document in it has unsaved changes: \(run.path)/a.txt")
  }

  func testAWorktreeThatCameIntoUseDuringItsCheckIsKept() throws {
    let run = try endRunPausingInspection()
    run.awaitInspection()
    windowUsage = WorktreeUsage(
      tabs: [WorktreeTabSnapshot(cwd: run.path, title: "", agentState: nil, isActive: false)])
    run.fixture.release()
    let kept = try settledWorktree(of: run.id)
    XCTAssertEqual(kept.state, .kept)
    XCTAssertEqual(kept.reason, "a tab is open in it: \(run.path)")
  }

  func testARunRerunDuringTheCheckKeepsItsWorktree() throws {
    let again = try CommandGate("again")
    let run = try endRunPausingInspection(
      "[ -e '\(path("first"))' ] && \(again.wait) || { : > '\(path("first"))'; exit 1; }")
    run.awaitInspection()
    _ = try runner.rerun(run.id)
    run.fixture.release()
    try assertTheRerunWorksInItsWorktree(run.id, at: run.path, until: again)
  }

  func testARunRerunWhileTheRemovalWaitsKeepsItsWorktree() throws {
    let repo = try openRepository()
    let (gate, again) = (try CommandGate(), try CommandGate("again"))
    try register(
      "job", Self.location("removeAlways"),
      steps: [
        Self.shell(
          "a",
          "\(gate.wait); [ -e '\(path("first"))' ] && \(again.wait)"
            + " || { : > '\(path("first"))'; exit 1; }")
      ])
    let id = try start("job")
    pumpMain(until: { runner.runs[id]?.directory != nil }, timeout: 20)
    let path = try worktree(of: id).path
    let leave = try occupyQueue(of: repo)
    try gate.open()
    _ = try ended(id)
    XCTAssertTrue(holds(for: 0.5) { (try? worktree(of: id))?.state == .ready })
    _ = try runner.rerun(id)
    leave()
    try assertTheRerunWorksInItsWorktree(id, at: path, until: again)
  }

  func testARerunThatFailedWhileTheRemovalWaitsKeepsItsWorktree() throws {
    let repo = try openRepository()
    let gate = try CommandGate()
    try register(
      "job", Self.location(),
      steps: [
        Self.shell(
          "a", "[ ! -e '\(path("second"))' ] && { : > '\(path("second"))'; \(gate.wait); }")
      ])
    let id = try start("job")
    pumpMain(until: { runner.runs[id]?.directory != nil }, timeout: 20)
    let leave = try occupyQueue(of: repo)
    try gate.open()
    XCTAssertEqual(try ended(id).status, .succeeded)
    XCTAssertTrue(holds(for: 0.5) { (try? worktree(of: id))?.state == .ready })
    _ = try runner.rerun(id, from: ["a"])
    XCTAssertEqual(try ended(id).status, .failed)
    leave()
    let kept = try settledWorktree(of: id)
    XCTAssertEqual(kept.state, .kept)
    XCTAssertEqual(kept.reason, "the run failed")
    XCTAssertEqual(GitWorktreeCondition(ofWorktreeAt: kept.path), .intact)
  }

  private func assertTheRerunWorksInItsWorktree(
    _ id: UUID, at path: String, until gate: CommandGate, file: StaticString = #filePath,
    line: UInt = #line
  ) throws {
    XCTAssertTrue(
      holds(for: 1) { GitWorktreeCondition(ofWorktreeAt: path) == .intact }, "動いている実行の作業場を消した",
      file: file, line: line)
    try gate.open()
    let removed = try settledWorktree(of: id, file: file, line: line)
    XCTAssertEqual(try stored(id).status, .succeeded, file: file, line: line)
    XCTAssertEqual(removed.state, .removed, removed.note ?? "", file: file, line: line)
  }

  func testAWorktreeAnotherJobIsWorkingInIsKept() throws {
    _ = try openRepository()
    let (gate, other) = (try CommandGate(), try CommandGate("other"))
    try register("job", Self.location("removeAlways"), steps: [Self.shell("a", gate.wait)])
    let id = try start("job")
    pumpMain(until: { runner.runs[id]?.directory != nil }, timeout: 20)
    let inner = try worktree(of: id).path + "/inner"
    try FileManager.default.createDirectory(atPath: inner, withIntermediateDirectories: false)
    let workspace = UUID()
    folders[workspace] = inner
    try register("job", steps: [Self.shell("a", other.wait)], in: workspace)
    let user = try runner.start(JobKey(workspace: workspace, id: "job"))
    pumpMain(until: { runner.runs[user]?.directory != nil }, timeout: 20)
    try gate.open()
    let kept = try settledWorktree(of: id)
    XCTAssertEqual(kept.state, .kept)
    XCTAssertEqual(kept.reason, "another job is using it: \(inner)")
    try other.open()
    XCTAssertEqual(try ended(user).status, .succeeded)
  }

  func testAWorktreeWithTabInCombiningSlashSubdirectoryIsKept() throws {
    let run = try endRunPausingInspection {
      WorktreeUsage(tabs: [
        WorktreeTabSnapshot(
          cwd: $0 + "/\u{0301}wt/feat-x", title: "", agentState: nil, isActive: false)
      ])
    }
    _ = try ended(run.id)
    pumpMain(
      until: {
        (try? worktree(of: run.id))?.state.isSettled == true
          || FileManager.default.fileExists(atPath: run.fixture.started)
      }, timeout: 20)
    windowUsage = WorktreeUsage()
    run.fixture.release()
    let kept = try settledWorktree(of: run.id)
    XCTAssertEqual(kept.state, .kept)
    XCTAssertEqual(kept.reason, "a tab is open in it: \(run.path)/\u{0301}wt/feat-x")
  }
}
