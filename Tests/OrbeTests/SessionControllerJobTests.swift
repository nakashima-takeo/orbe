import Foundation
import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class SessionControllerJobTests: OrbeTestCase {
  private let workspaces = (main: UUID(), other: UUID())
  private var session: SessionController!
  private var runner: JobRunner!
  private var wire: ControlWire!

  override func setUpWithError() throws {
    try super.setUpWithError()
    try HarnessEngineTestSupport.stageBundledOrbeMcp()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    XCTAssertTrue(
      WorkspacePersistence.save(
        WorkspacesFile(
          version: WorkspacePersistence.version, activeWorkspace: 0,
          workspaces: [("main", workspaces.main), ("other", workspaces.other)].map {
            WorkspaceState(
              name: $0, rootPath: TestScratch.caseDir.path, activeTab: 0, tabs: [], id: $1)
          })))
    session = SessionController(terminals: TabTerminalsFake())
    session.start()
    JobRunnerTests.useFakeCLIs(in: session)
    runner = JobRunner(
      extensionCatalog: { [unowned self] in session.harnessRuntimeCatalog(workspaceId: $0) },
      workspaceFolder: { [unowned self] id in
        session.workspaces.first { $0.id == id }?.rootPath
      },
      windowUsage: { [unowned self] in session.tabUsage() },
      harness: JobConversations(session.harnessRuntime))
    session.connectJobs(runner)
    session.attention.connect(runner)
    wire = ControlWire(target: nil, jobs: runner)
    ControlServer.shared.target = session
    pumpMain(until: { runner.phase == .ready }, "ジョブを操作できるようにならない")
  }

  override func tearDown() {
    wire.teardown()
    runner.closeAndStop()
    pumpMain(until: { runner.isIdle }, timeout: 20, "会話が残っている")
    session.finalizeHarnessForTermination()
    (wire, runner, session) = (nil, nil, nil)
    super.tearDown()
  }

  private func call(_ method: String, _ params: [String: Any]) throws -> [String: Any] {
    let response = wire.request(id: 1, method: method, params: params)
    return try XCTUnwrap(response?["result"] as? [String: Any], "\(response ?? [:])")
  }

  private func hub(of body: HarnessTabBody) -> HarnessHub? {
    if case .live(let hub) = body.binding { hub } else { nil }
  }

  func testAConversationOfAJobIsOpenedAnsweredAndTakenOverWithoutAWindow() throws {
    session.attention.screenDidChange(ScreenVisibility(isKey: true))
    _ = try runner.setJob(
      JobStoreTests.define("job", steps: [JobRunnerTests.agent("a", "!permission deploy")]),
      in: workspaces.main, basedOn: nil)
    let run = try runner.start(JobKey(workspace: workspaces.main, id: "job"))
    pumpMain(
      until: { runner.runs[run]?.status == .waitingInput }, timeout: 20, "確認待ちにならない")
    let wait = try XCTUnwrap(runner.conversationWaits.first)
    XCTAssertEqual(
      session.activeTab?.harnessBody?.conversationId, wait.conversation,
      "タブの無い workspace に、会話のタブを見せない")
    XCTAssertEqual(
      session.attention.list.transient?.jobNotice?.wait, wait, "会話のタブを見せて、知らせなかった")

    let opened = try call("job_open_conversation", ["runId": run.uuidString])

    let tab = try XCTUnwrap(session.activeTab)
    let body = try XCTUnwrap(tab.harnessBody)
    XCTAssertEqual(opened["tabId"] as? Int, tab.id)
    XCTAssertEqual(opened["conversationId"] as? String, body.conversationId.uuidString)
    let shared = try XCTUnwrap(hub(of: body))
    try shared.answer(
      inquiryId: XCTUnwrap(shared.currentInquiry).id, with: .permission(optionId: "allow"))
    pumpMain(until: { runner.runs[run] == nil }, timeout: 20, "実行が終わらない")
    XCTAssertEqual(try runner.store.run(run)?.run.get().status, .succeeded)
    pumpMain(until: { hub(of: body)?.owner == .tab }, timeout: 20, "終わった会話をタブが引き継ぐ")
  }

  func testChangesOfTheJobsReachTheScreenOnceATurn() throws {
    var count = 0
    let onChange = session.onChange
    session.onChange = { change in
      if case .jobsChanged = change { count += 1 }
      onChange?(change)
    }
    let job = JobKey(workspace: workspaces.main, id: "job")
    _ = try runner.setJob(JobStoreTests.define("job"), in: job.workspace, basedOn: nil)
    try runner.setEnabled(false, job)
    XCTAssertEqual(count, 0)
    pumpMain(until: { count > 0 }, "変化が届かない")
    nextTurn()
    XCTAssertEqual(count, 1)
    XCTAssertEqual(session.attention.jobSummary(), .disabled)
    XCTAssertEqual(session.attention.listedJobs().map(\.key), [job])
  }

  func testAMovedOrRemovedWorkspaceReachesItsJobsWithoutAWindow() throws {
    let moved = TestScratch.caseDir.appendingPathComponent("moved")
    try FileManager.default.createDirectory(at: moved, withIntermediateDirectories: true)
    let watch: JobFields = [
      "id": "w", "kind": "watchCommand", "shell": "true", "intervalSeconds": 3600,
      "on": "outputChanged",
    ]
    _ = try runner.setJob(
      JobStoreTests.define("job", ["triggers": [watch]]), in: workspaces.other, basedOn: nil)
    let trigger = TriggerAddress(
      job: JobKey(workspace: workspaces.other, id: "job"), trigger: "w")
    let checkedFolder = { self.runner.eventTriggers[trigger]?.state.lastCheck?.folder }
    pumpMain(until: { checkedFolder() == TestScratch.caseDir.path }, "前提: 元の場所で監視する")

    let target = workspaces.other.uuidString
    _ = try call("set_workspace_root", ["workspaceId": target, "rootPath": moved.path])
    pumpMain(until: { checkedFolder() == moved.path }, "移した場所で監視し直す")

    _ = try call("remove_workspace", ["workspaceId": target])
    XCTAssertEqual(runner.jobCount(in: workspaces.other), 0)
  }
}
