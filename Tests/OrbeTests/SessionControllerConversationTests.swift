import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class SessionControllerConversationTests: OrbeTestCase {
  private typealias Support = HarnessEngineTestSupport

  private var session: SessionController?

  override func setUpWithError() throws {
    try super.setUpWithError()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    try Support.stageBundledOrbeMcp()
  }

  override func tearDown() {
    session.map(end)
    session = nil
    super.tearDown()
  }

  private func start(
    _ workspaces: [String] = ["main"], adapters: [HarnessAgentKind] = [.claude]
  ) throws -> SessionController {
    var global = SettingsLayer()
    for kind in adapters {
      global[SettingKeys.harnessAdapterCommand(for: kind)] = fakeACPCommand(kind)
    }
    SettingsPersistence.saveGlobal(global)
    XCTAssertTrue(
      WorkspacePersistence.save(
        WorkspacesFile(
          version: WorkspacePersistence.version, activeWorkspace: 0,
          workspaces: workspaces.map {
            WorkspaceState(name: $0, rootPath: TestScratch.caseDir.path, activeTab: 0, tabs: [])
          })))
    return restart()
  }

  private func restart() -> SessionController {
    let session = SessionController(terminals: TabTerminalsFake())
    self.session = session
    session.start()
    return session
  }

  private func end(_ session: SessionController) {
    session.beginTerminationGuard()
    Support.awaitMainVoid { await session.beginShutdownAllHarnesses().value }
    session.finalizeHarnessForTermination()
    session.flushSave()
  }

  private func fakeACPCommand(_ kind: HarnessAgentKind) -> String {
    "'\(HarnessTestSupport.fakeACPPath)' --cli-style \(kind.rawValue)"
  }

  private func send(
    _ text: String, in session: SessionController, workspace index: Int = 0
  ) throws -> HarnessTabBody {
    let opened = try XCTUnwrap(
      session.launchHarnessTab(workspaceIndex: index, cwd: nil, firstInput: text))
    let tab = session.store.allTabs().map(\.tab).first { $0.id == opened.tabId }
    return try XCTUnwrap(tab?.harnessBody)
  }

  private func liveHub(of body: HarnessTabBody) throws -> HarnessHub {
    var live: HarnessHub?
    pumpMain(
      until: {
        if case .live(let hub) = body.binding { live = hub }
        return live != nil
      }, "会話がつながる")
    return try XCTUnwrap(live)
  }

  func testAConversationIsAnsweredEndedAndResumed() throws {
    let first = try start()
    let body = try send("!say hello", in: first)
    let hub = try liveHub(of: body)
    Support.waitForOutcomes(in: hub, atLeast: 1)
    hub.submitHuman("!permission deploy")
    let inquiry = try Support.waitForPermission(in: hub, title: "deploy")
    try hub.answer(inquiryId: inquiry.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: hub, atLeast: 2)
    body.stash.add("次の依頼")
    end(first)

    let second = restart()
    let restored = try XCTUnwrap(second.activeTab?.harnessBody)
    XCTAssertEqual(restored.conversationId, body.conversationId)
    XCTAssertEqual(restored.stash.items.map(\.text), ["次の依頼"])
    let resumed = try liveHub(of: restored)
    XCTAssertTrue(Support.messages(in: resumed, sessionId: "s1").contains("hello"))
    resumed.submitHuman("!say again")
    Support.waitForOutcomes(in: resumed, atLeast: 3)
    XCTAssertTrue(second.flushSave())
    XCTAssertEqual(
      try XCTUnwrap(WorkspacePersistence.load()).workspaces[0].tabs.map(\.payload),
      [.harness(conversationId: body.conversationId)])
  }

  func testSendingFromHomeOpensATabAndLeavesAnEmptyHome() throws {
    let session = try start()
    let home = try XCTUnwrap(session.store.home).tab
    session.select(.tab(home), inWorkspaceAt: try XCTUnwrap(session.store.homeIndex))
    let body = try XCTUnwrap(home.harnessBody)
    body.stash.add("次の依頼")

    XCTAssertTrue(session.submitFreshFirstInput(.composer("!say hello"), for: home))

    Support.waitForOutcomes(in: try liveHub(of: body), atLeast: 1)
    XCTAssertTrue(session.activeTab === home, "送った会話を選び続ける")
    let next = try XCTUnwrap(session.store.home).tab
    XCTAssertFalse(next === home)
    XCTAssertEqual(next.harnessBody?.stash.items.map(\.text), ["次の依頼"])
    let store = session.harnessConversationStore
    XCTAssertEqual(try store.loadStash(scope: .home).map(\.text), ["次の依頼"])
    XCTAssertEqual(try store.loadStash(scope: .conversation(body.conversationId)), [])
  }

  func testSendingFromStashLeavesTheUnreadHomeDraftOnHome() throws {
    let saved = HarnessConversationStore.open()
    saved.scheduleComposerDraftSave("書きかけ", scope: .home)
    saved.close()
    let session = try start()
    let home = try XCTUnwrap(session.store.home).tab
    session.select(.tab(home), inWorkspaceAt: try XCTUnwrap(session.store.homeIndex))
    let body = try XCTUnwrap(home.harnessBody)
    let sending = try XCTUnwrap(body.stash.add("!say hello"))

    XCTAssertTrue(session.submitFreshFirstInput(.stash(sending), for: home))

    XCTAssertFalse(try XCTUnwrap(session.store.home).tab === home)
    let store = session.harnessConversationStore
    XCTAssertEqual(try store.loadComposerDraft(scope: .home), "書きかけ")
    XCTAssertNil(try store.loadComposerDraft(scope: .conversation(body.conversationId)))
  }

  func testRemovingAWorkspaceEndsItsConversations() throws {
    let session = try start(["main", "other"])
    let body = try send("!say hello", in: session, workspace: 1)
    let id = body.conversationId.uuidString
    let hub = try liveHub(of: body)
    Support.waitForOutcomes(in: hub, atLeast: 1)
    body.stash.add("次の依頼")

    session.closeWorkspace(1, origin: .controlAPI)

    XCTAssertTrue(hub.isClosing)
    pumpMain(
      until: { !session.harnessHubRegistry.openConversationIds.contains(id) }, "会話の終了")
    let store = session.harnessConversationStore
    XCTAssertEqual(try store.listConversations(restorableOnly: true).map(\.id), [id])
    XCTAssertEqual(
      try store.loadStash(scope: .conversation(body.conversationId)).map(\.text), ["次の依頼"])
  }

  func testAFirstInputThatCannotStartWaitsInStashUntilTheAdapterIsConfigured() throws {
    let session = try start(adapters: [])
    let body = try send("!say later", in: session)
    let store = session.harnessConversationStore
    let database = try store.requireDatabase()
    let scope = HarnessConversationScope.conversation(body.conversationId)
    XCTAssertEqual(body.connectFailure, .adapterNotInstalled(nil))
    XCTAssertEqual(try database.loadStash(scope: scope).map(\.text), ["!say later"])

    session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand(.claude)),
      scope: .global)

    let hub = try liveHub(of: body)
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("later"))
    XCTAssertEqual(try database.loadStash(scope: scope), [])
  }

  func testUndeliveredInputGoesToStashInTheOrderItWasSent() throws {
    let session = try start()
    let body = try send("!say hello", in: session)
    let hub = try liveHub(of: body)
    Support.waitForOutcomes(in: hub, atLeast: 1)

    hub.notify(
      .recoveredInput(
        ["一", "二"].map { HarnessDelivery(kind: .human, summary: $0, shown: $0, text: $0) }))

    XCTAssertEqual(
      try session.harnessConversationStore.loadStash(scope: .conversation(body.conversationId))
        .map(\.text), ["一", "二"])
  }

  func testAConversationWithoutAvailableModelsIsReviewedAtTheRecoveryTime() throws {
    let session = try start(adapters: [.claude, .codex])
    let usage = session.harnessRuntime.usageStore
    var clock = Date(timeIntervalSince1970: 1_800_000_000)
    usage.now = { clock }
    let recoveryAt = clock.addingTimeInterval(3_600)
    let elapsed = AsyncGate()
    let scheduler = session.harnessRuntime.fallbackRecoveryScheduler
    scheduler.sleep = { _ in
      guard await elapsed.wait() else { throw CancellationError() }
    }
    let config = session.harnessConfigStore
    try config.recordManualSelection(kind: .claude, model: "fake-small")
    try config.setPoolReserved(true, kind: .claude, poolId: HarnessQuotaPool.claudeBasePoolId)
    try config.setGlobalFallbackPriority(
      [HarnessFallbackCandidate(kind: .codex, model: "fake-large")])
    usage.handleSignal(
      .quotaExceeded(
        kind: .codex, model: "fake-large", sessionModelHints: nil,
        detail: HarnessTurnQuotaExceeded(
          poolId: HarnessQuotaPool.codexBasePoolId, meterId: nil, resetsAt: recoveryAt,
          rateLimit: nil, source: .acpError)))

    let body = try send("回復待ちの依頼", in: session)

    XCTAssertNotNil(body.connectFailure)
    XCTAssertEqual(scheduler.scheduledAt, recoveryAt)
    pumpMain(until: { elapsed.hasEntered }, "回復時刻の見直しを予約する")
    clock = recoveryAt.addingTimeInterval(HarnessFallbackRecoveryScheduler.margin)
    elapsed.release()
    pumpMain(until: { body.connectFailure == nil }, "回復時刻に始められるようになる")
    XCTAssertEqual(body.stash.items.map(\.text), ["回復待ちの依頼"])
  }
}
