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

  func testTheWatchExampleCallsTheOtherJobWhenMainMoves() throws {
    var now = Self.at("10:00")
    let repository = try TempGitRepo()
    repository.addOrigin()
    folders[Self.workspace] = repository.dir.path
    openRunner { now }
    try register(
      "deploy", ["params": ["env": ["default": "production"]]],
      steps: [Self.shell("a", "echo \"$TARGET\"", ["env": ["TARGET": "{{params.env}}"]])])
    try registerExample("follow-main")
    check("follow-main", trigger: "main-moved")
    XCTAssertEqual(try runs(of: "follow-main"), [])

    try repository.advanceOrigin(writing: "b.txt", "two\n")
    now += 300
    check("follow-main", trigger: "main-moved")

    let run = try XCTUnwrap(settledRuns(of: "follow-main").first)
    XCTAssertEqual(run.status, .succeeded)
    let called = try stored(XCTUnwrap(run.steps["deploy"]?.calledRun))
    XCTAssertEqual(called.result("a")?.output, "staging")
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
