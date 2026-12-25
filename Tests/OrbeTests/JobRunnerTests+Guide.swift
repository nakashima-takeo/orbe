import Foundation
import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobRunnerTests {
  private typealias Support = HarnessEngineTestSupport

  private func example(_ id: String) throws -> JSONValue {
    try XCTUnwrap(JobGuide.examples.map(\.definition).first { $0["id"] == .string(id) })
  }

  private func registerExample(_ id: String) throws {
    _ = try runner.setJob(JobDefinition(example(id)), in: Self.workspace, basedOn: nil)
  }

  func testTheGuideIsReadWithoutTheRunnerAndItsExamplesAreAcceptedAsWritten() throws {
    openRunner()
    serveControl()
    let bridge = try startMcpSession()
    ControlServer.shared.jobs = nil

    let reply = try bridge.call("job_guide")

    let codexCutsAt = 40_000
    XCTAssertLessThan(reply.text.utf8.count, codexCutsAt)
    guard case .object(let guide) = try reply.json(),
      case .array(let sections)? = guide["sections"],
      case .array(let examples)? = guide["examples"]
    else { return XCTFail(reply.text) }
    XCTAssertEqual(sections.count, JobGuide.sections.count)
    XCTAssertEqual(examples.count, JobGuide.examples.count)

    ControlServer.shared.jobs = runner
    let workspace: [String: JSONValue] = ["workspaceId": .string(Self.workspace.uuidString)]
    let resource = try bridge.call(
      "job_resource_set", ["name": .string("deploy-target"), "capacity": .number(1)])
    XCTAssertFalse(resource.isError, resource.text)
    for example in examples {
      guard case .string(let tool)? = example["tool"], let definition = example["definition"]
      else { return XCTFail("\(example)") }
      let arguments = ["definition": definition].merging(tool == "job_set" ? workspace : [:]) { $1 }
      let registered = try bridge.call(tool, arguments)
      XCTAssertFalse(registered.isError, registered.text)
      XCTAssertEqual(try registered.json()["warnings"] ?? .array([]), .array([]), registered.text)
    }
  }

  private struct NightlyRun {
    let fix: String
    let review: String
    let failing: String?
  }

  private func answerPrompts(_ scriptsByMention: [String: String]) throws {
    let scripts = path("scripts.json")
    try JSONEncoder().encode(scriptsByMention).write(to: URL(fileURLWithPath: scripts))
    let settings = Self.fakeHarnessSettings(options: " --scripts-by-mention '\(scripts)'")
    harness.effectiveSettingsForWorkspace = { _ in settings }
  }

  private func remoteHead(_ branch: String, of repository: TempGitRepo) -> String? {
    repository.git(["ls-remote", "origin", "refs/heads/\(branch)"]).stdoutText
      .split(separator: "\t").first.map(String.init)
  }

  func testTheNightlyExamplePushesOnlyAFixThatPassesTheTestAndTheReview() throws {
    try Support.stageBundledOrbeMcp()
    let repository = try openRepository { Self.at("10:00") }
    let failure = "a.txt is not two"
    try repository.write(
      "Makefile", "test:\n\t@grep -qx two a.txt || { echo '\(failure)'; exit 1; }\n")
    XCTAssertTrue(repository.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repository.git(["commit", "-qm", "test"]).isSuccess)
    repository.addOrigin()
    _ = try runner.setCalendar(JobCalendarDefinition(example("jp-business")), basedOn: nil)
    try registerExample("nightly-fix")
    let edit = "echo two > a.txt"
    let fix = "\(edit) && git commit -qam fix && git rev-parse HEAD"
    let (approval, refusal) = (#"echo '{"ok": true}'"#, #"echo '{"ok": false}'"#)
    let cases = [
      NightlyRun(fix: fix, review: approval, failing: nil),
      NightlyRun(fix: fix, review: refusal, failing: "push"),
      NightlyRun(fix: "echo x", review: approval, failing: "retest"),
      NightlyRun(fix: edit, review: approval, failing: "push"),
      NightlyRun(fix: "\(fix) && touch b.txt", review: approval, failing: "push"),
      NightlyRun(
        fix: fix, review: "echo one > a.txt && git commit -qam x && \(approval)",
        failing: "retest"),
      NightlyRun(
        fix: "\(edit) && git update-index --assume-unchanged a.txt", review: approval,
        failing: "push"),
    ]

    for nightly in cases {
      try answerPrompts([failure: nightly.fix, "見直し": nightly.review])
      let id = try start("nightly-fix")
      let worktree = try settledWorktree(of: id)
      let run = try stored(id)
      let isPushed = nightly.failing == nil
      let failed = run.statuses.filter { $0.value == .failed }.keys
      XCTAssertEqual(run.status, isPushed ? .succeeded : .failed, "\(run.steps)")
      XCTAssertEqual(Set(failed), Set(["test", nightly.failing].compactMap(\.self)), nightly.fix)
      XCTAssertEqual(worktree.state, isPushed ? .removed : .kept, worktree.note ?? "")
      let pushed = isPushed ? try XCTUnwrap(run.result("fix")?.output) : nil
      XCTAssertEqual(remoteHead(worktree.branch, of: repository), pushed, "\(run.steps)")
    }

    try repository.advanceOrigin(writing: "a.txt", "two\n")
    let id = try start("nightly-fix")
    let worktree = try settledWorktree(of: id)
    let run = try stored(id)
    XCTAssertEqual(run.status, .succeeded)
    XCTAssertEqual(run.statuses.filter { $0.value != .skipped }, ["test": .succeeded])
    XCTAssertNil(remoteHead(worktree.branch, of: repository))
  }

  func testTheDeployExamplePushesOnlyNewCommitsAndRecordsEveryEnd() throws {
    let repository = try TempGitRepo()
    let hook = URL(fileURLWithPath: repository.addOrigin()).appendingPathComponent(
      "hooks/pre-receive")
    XCTAssertTrue(
      repository.git(["push", "-q", "origin", "main:staging", "main:refs/tags/staging"]).isSuccess)
    try repository.advanceOrigin(writing: "b.txt", "two\n")
    folders[Self.workspace] = repository.root
    openRunner(isTimed: true)
    try registerExample("deploy")
    func request(_ env: String) throws -> EventOutcome? {
      try emit(.object(["env": .string(env)]), event: "deploy-requested")["deploy"]
    }
    func requested(_ env: String) throws -> UUID {
      let run: UUID? = if case .accepted(let id)? = try request(env) { id } else { nil }
      return try XCTUnwrap(run, "起動していない: \(env)")
    }
    func assertEnded(
      _ id: UUID, _ status: JobRunStatus, _ record: String, line: UInt = #line
    ) throws {
      let run = try ended(id, line: line)
      XCTAssertEqual(run.status, status, "\(run.steps)", line: line)
      let result = try runner.store.artifacts(of: id).appendingPathComponent("result.txt")
      XCTAssertEqual(try String(contentsOf: result, encoding: .utf8), record, line: line)
    }

    try assertEnded(requested("production"), .failed, "deploy: skipped\n")

    try "#!/bin/sh\nexit 1\n".write(to: hook, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
    let refused = try requested("staging")
    for attempt in 1...2 { try pass(30, "\(attempt) 回目の再試行までの間") }
    try assertEnded(refused, .failed, "deploy: failed\n")
    XCTAssertEqual(try attempts(refused, "deploy").count, 3)

    try FileManager.default.removeItem(at: hook)
    let deployed = try requested("staging")
    try assertEnded(deployed, .succeeded, "deploy: succeeded\n")
    XCTAssertEqual(
      try stored(deployed).result("check")?.json, .object(["commits": .number(1)]))
    XCTAssertEqual(
      remoteHead("staging", of: repository), try XCTUnwrap(remoteHead("main", of: repository)))

    try assertEnded(start("deploy"), .succeeded, "deploy: skipped\n")
    let unknown = try start("deploy", ["env": .string("main")])
    try assertEnded(unknown, .failed, "deploy: skipped\n")
    XCTAssertEqual(try stored(unknown).statuses["check"], .failed)
    XCTAssertEqual(try request("test"), .notMatched)
  }

  func testTheWatchExampleDeploysWhenMainMoves() throws {
    var now = Self.at("10:00")
    let repository = try openRepository { now }
    repository.addOrigin()
    XCTAssertTrue(repository.git(["push", "-q", "origin", "main:staging"]).isSuccess)
    try registerExample("deploy")
    try registerExample("follow-main")
    check("follow-main", trigger: "main-moved")
    XCTAssertEqual(try runs(of: "follow-main"), [])

    try repository.advanceOrigin(writing: "b.txt", "two\n")
    now += 300
    check("follow-main", trigger: "main-moved")

    let run = try XCTUnwrap(settledRuns(of: "follow-main").first)
    XCTAssertEqual(run.status, .succeeded, "\(run.steps)")
    let called = try XCTUnwrap(run.steps["deploy"]?.calledRun)
    assertRemoved(try settledWorktree(of: called), from: repository)
    XCTAssertEqual(
      remoteHead("staging", of: repository), try XCTUnwrap(remoteHead("main", of: repository)))
  }

  func testTheInvestigationExampleTellsTheAgentWhichRunFailed() throws {
    try Support.stageBundledOrbeMcp()
    openRunner()
    try register("deploy", steps: [Self.shell("a", "false")])
    try registerExample("investigate-deploy")

    let failed = try start("deploy")
    _ = try settledRuns(of: "deploy")
    _ = try ended(start("investigate-deploy"))

    let runs = try settledRuns(of: "investigate-deploy")
    XCTAssertEqual(runs.map(\.status), [.succeeded, .succeeded])
    for (run, mention) in zip(runs, [failed.uuidString, "（手動の起動）"]) {
      let conversation = try XCTUnwrap(run.result("investigate")?.conversation)
      let entries = try harness.conversationStore.loadConversation(id: conversation.uuidString)
        .sessions[0].entries
      XCTAssertTrue("\(entries)".contains("ジョブ deploy の実行 \(mention) が失敗しました。"), "\(entries)")
    }
  }
}
