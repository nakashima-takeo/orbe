import Foundation
import OrbeRemoteWire
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class SessionControllerRemoteStateTests: OrbeTestCase {
  private typealias Support = HarnessEngineTestSupport

  private var tabTerminals = TabTerminalsFake()
  private var session: SessionController!
  private var wire: ControlWire!
  private var receiver: RemoteStateReceiver!
  private let ids = (main: UUID(), other: UUID())

  override func setUpWithError() throws {
    try super.setUpWithError()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    tabTerminals = TabTerminalsFake()
  }

  override func tearDown() {
    disconnect()
    if let session { end(session) }
    session = nil
    super.tearDown()
  }

  private func serve(main: [TabState], other: [TabState] = []) throws {
    XCTAssertTrue(
      WorkspacePersistence.save(
        WorkspacesFile(
          version: WorkspacePersistence.version, activeWorkspace: 0,
          workspaces: [("main", main, ids.main), ("other", other, ids.other)].map {
            WorkspaceState(
              name: $0, rootPath: TestScratch.caseDir.path, activeTab: 0, tabs: $1, id: $2)
          })))
    try start()
  }

  private func start() throws {
    session = SessionController(terminals: tabTerminals)
    session.start()
    wire = ControlWire(target: nil)
    ControlServer.shared.target = session
    receiver = try RemoteStateReceiver(sharingServerWith: wire)
  }

  private func disconnect() {
    receiver?.close()
    wire?.teardown()
    (receiver, wire) = (nil, nil)
  }

  private func end(_ session: SessionController) {
    session.beginTerminationGuard()
    Support.awaitMainVoid { await session.beginShutdownAllHarnesses().value }
    session.finalizeHarnessForTermination()
    session.flushSave()
  }

  private func useFakeCLIs() throws {
    try Support.stageBundledOrbeMcp()
    var global = SettingsLayer()
    for kind in [HarnessAgentKind.claude, .codex] {
      global[SettingKeys.harnessAdapterCommand(for: kind)] =
        "'\(HarnessTestSupport.fakeACPPath)' --cli-style \(kind.rawValue)"
    }
    SettingsPersistence.saveGlobal(global)
  }

  private func tab(_ id: Int) throws -> WorkspaceTab {
    try XCTUnwrap(session.store.allTabs().map(\.tab).first { $0.id == id })
  }

  private func terminal(_ tabId: Int) -> TabTerminalFake? {
    tabTerminals.made.last { $0.tabId == tabId }
  }

  private func result(_ method: String, _ params: [String: Any] = [:]) throws -> [String: Any] {
    let response = wire.request(id: 1, method: method, params: params)
    return try XCTUnwrap(response?["result"] as? [String: Any], "\(response ?? [:])")
  }

  private func hub(of tab: WorkspaceTab) -> HarnessHub? {
    if case .live(let hub) = tab.harnessBody?.binding { hub } else { nil }
  }

  func testWorkspacesAreFollowed() throws {
    try serve(main: [.terminal(cwd: "/tmp", id: 1)])
    let moved = TestScratch.caseDir.appendingPathComponent("moved").path

    var created: UUID?
    try receiver.assertFollows("workspace の作成") {
      created = session.createWorkspace(name: "web", rootPath: "/tmp")
    }
    let index = try XCTUnwrap(session.workspaces.firstIndex { $0.id == created })
    try receiver.assertFollows("workspace の名前") { session.renameWorkspace(index, to: "site") }
    try receiver.assertFollows("workspace の場所") { session.setWorkspaceDir(index, to: moved) }
    let row = try XCTUnwrap(receiver.state.workspaces.first { $0.id == created })
    XCTAssertEqual([row.name, row.rootPath], ["site", moved])
    try receiver.assertFollows("workspace の削除") {
      session.closeWorkspace(index, origin: .controlAPI)
    }
    XCTAssertFalse(receiver.state.workspaces.contains { $0.id == created })
  }

  func testTabsAndTheirOrderAreFollowed() throws {
    try serve(main: [
      .terminal(cwd: "/work/one", id: 1), .terminal(cwd: "/work/one", id: 2),
      .terminal(cwd: "/work/two", id: 3),
    ])
    let order = { [unowned self] in receiver.state.tabs.map(\.tabId) }

    try receiver.assertFollows("並べ替え") { session.moveTab(from: 0, to: 2) }
    XCTAssertEqual(order(), [2, 1, 3])
    try receiver.assertFollows("まとまりの並べ替え") { session.moveSegment(containing: 2, to: 0) }
    XCTAssertEqual(order(), [3, 2, 1])
    try receiver.assertFollows("まとまりの変更") { try tab(1).report(.pwd("/work/two")) }
    XCTAssertEqual(order(), [3, 1, 2])

    var opened: Int?
    try receiver.assertFollows("タブを開く") {
      opened = session.openTab(workspaceIndex: 0, cwd: "/work/two")?.tabId
    }
    let new = try XCTUnwrap(opened)
    XCTAssertEqual(receiver.tab(new)?.dormant, false)
    setReportedState(try tab(new), "idle", sessionId: "s-1")
    try receiver.assertFollows("タブを閉じる") {
      session.closeTab(try tab(new), origin: .controlAPI)
    }
    XCTAssertNil(receiver.tab(new))
    try receiver.assertFollows("閉じた会話を戻す") {
      _ = try result("restore_sessions", ["sessionIds": ["s-1"]])
    }
    let restored = try XCTUnwrap(receiver.state.tabs.first { ![1, 2, 3].contains($0.tabId) })
    XCTAssertEqual(restored.agent, "claude")
    XCTAssertTrue(restored.dormant)
  }

  func testNamesAreFollowed() throws {
    try serve(main: [.terminal(cwd: "/work/one", id: 1)])
    let title = { [unowned self] in receiver.tab(1)?.title }

    try receiver.assertFollows("cwd") { try tab(1).report(.pwd("/work/three")) }
    XCTAssertEqual(title(), try tab(1).displayTitle(workspaceRoot: TestScratch.caseDir.path))
    try receiver.assertFollows("端末のタイトル") { try tab(1).report(.title("build")) }
    XCTAssertEqual(title(), "build")
    try receiver.assertFollows("明示の名前") { session.renameTab(try tab(1), to: "見張り") }
    XCTAssertEqual(title(), "見張り")
  }

  func testTheAgentInATerminalIsFollowed() throws {
    try serve(main: [.terminal(cwd: "/tmp", id: 1)])
    let tab = try tab(1)
    let instant = Date(timeIntervalSince1970: 1_798_693_950.1234)
    XCTAssertNil(receiver.tab(1)?.agent)

    try receiver.assertFollows("質問") {
      setReportedState(
        tab, "waiting", at: instant, message: AgentMessage(text: "どちらで進めますか"), sessionId: "s-1")
    }
    let waiting = try XCTUnwrap(receiver.tab(1))
    XCTAssertEqual(
      [waiting.kind, waiting.agent, waiting.agentState, waiting.message],
      ["terminal", "claude", "waiting", "どちらで進めますか"])
    XCTAssertEqual(waiting.stateChangedAt, RemoteTimestamp(instant))

    try receiver.assertFollows("質問の文言") {
      setReportedState(tab, "waiting", message: AgentMessage(text: "消しますか"), sessionId: "s-1")
    }
    XCTAssertEqual(receiver.tab(1)?.message, "消しますか")
    for (state, shown) in [("working", nil), ("done", "終わりました"), ("idle", nil)] {
      try receiver.assertFollows(state) {
        setReportedState(tab, state, message: AgentMessage(text: "終わりました"), sessionId: "s-1")
      }
      XCTAssertEqual(receiver.tab(1)?.agentState, state)
      XCTAssertEqual(receiver.tab(1)?.message, shown, state)
    }
    try receiver.assertFollows("エージェントの終了") { clearAgentState(tab) }
    XCTAssertNil(receiver.tab(1)?.agentState)
    XCTAssertNil(receiver.tab(1)?.stateChangedAt)
  }

  func testReconnectedAndLostTerminalsAreFollowed() throws {
    tabTerminals.isListing = true
    try serve(main: [.terminal(cwd: "/tmp", id: 1), .terminal(cwd: "/tmp", id: 2)])
    let running = try [
      (1, ids.main, "s-1", AgentReport.Message.turnFailed(detail: "上限")),
      (7, ids.other, "s-7", .text(.init(text: "完了"))),
    ].map { id, workspace, session, message in
      RunningTerminal(
        id: TerminalID(id), title: nil, workingDirectory: "/tmp",
        kept: try KeptTab(
          tabId: id, workspaceId: workspace,
          agent: AgentSession(command: "claude", sessionId: session),
          report: AgentReport(state: "done", message: message, stateChangedAt: Date())
        ).encoded())
    }

    try receiver.assertFollows("つなぎ直し") { tabTerminals.finishListing(running) }
    tabTerminals.finishCatchingUp()
    XCTAssertEqual(receiver.tab(7)?.message, "完了")
    let failure = try XCTUnwrap(receiver.tab(1)?.message)

    try receiver.assertFollows("表示言語") { session.setLanguage(.en) }
    XCTAssertNotEqual(receiver.tab(1)?.message, failure)

    try receiver.assertFollows("端末ホストの停止") {
      tabTerminals.made.forEach { $0.status = .lost }
      tabTerminals.onLost?(true)
    }
    XCTAssertEqual(receiver.tab(7)?.dormant, true, "前面に無い workspace のタブは、休眠に戻る")
  }

  func testDormantTabsAreListedWithoutWakingThem() throws {
    try serve(
      main: [.terminal(cwd: "/tmp", id: 1)],
      other: [.terminal(cwd: "/tmp", id: 2), .terminal(cwd: "/tmp", id: 3)])
    let dormant = { [unowned self] in
      Dictionary(uniqueKeysWithValues: receiver.state.tabs.map { ($0.tabId, $0.dormant) })
    }

    XCTAssertEqual(dormant(), [1: false, 2: true, 3: true])
    XCTAssertEqual([2, 3].map { terminal($0)?.launches.count }, [0, 0])
    let listed = try XCTUnwrap(result("list_tabs")["tabs"] as? [[String: Any]])
    XCTAssertEqual(receiver.state.tabs.map(\.tabId), listed.compactMap { $0["tabId"] as? Int })
    XCTAssertEqual(
      receiver.state.workspaces.map(\.id), session.workspaces.map(\.id), "Home の workspace も出る")

    let index = try XCTUnwrap(session.workspaces.firstIndex { $0.id == ids.other })
    try receiver.assertFollows("休眠のタブを選ぶ") { session.switchWorkspace(to: index) }
    XCTAssertEqual(dormant()[2], false)
  }

  func testAConversationIsFollowedThroughAHandoff() throws {
    try useFakeCLIs()
    try serve(main: [.terminal(cwd: TestScratch.caseDir.path, id: 1)])
    var opened: Int?
    try receiver.assertFollows("会話を始める") {
      opened =
        session.launchHarnessTab(workspaceIndex: 0, cwd: nil, firstInput: "!permission deploy")?
        .tabId
      let tab = try tab(XCTUnwrap(opened))
      pumpMain(until: { hub(of: tab)?.currentInquiry != nil }, "確認待ちにならない")
    }
    let id = try XCTUnwrap(opened)
    let tabHub = try XCTUnwrap(hub(of: tab(id)))
    let waiting = try XCTUnwrap(receiver.tab(id))
    XCTAssertEqual(
      [waiting.kind, waiting.agent, waiting.agentState], ["harness", "claude", "waiting"])
    XCTAssertNotNil(waiting.message)
    XCTAssertFalse(waiting.dormant || waiting.heldByJob)

    try receiver.assertFollows("確認への答え") {
      try tabHub.answer(
        inquiryId: XCTUnwrap(tabHub.currentInquiry).id, with: .permission(optionId: "allow"))
      Support.waitForOutcomes(in: tabHub, atLeast: 1)
    }
    XCTAssertEqual(receiver.tab(id)?.agentState, "done")
    try receiver.assertFollows("未読の応答を見る") { try tab(id).harnessBody?.consumeDoneState() }
    let before = try XCTUnwrap(receiver.tab(id))

    try receiver.assertFollows("引き継ぎ") {
      let result = try Support.awaitMain {
        await tabHub.handoffRoot(to: .codex, model: .explicit("fake-large"), origin: .manual)
      }
      XCTAssertEqual(result, .switched(kind: .codex, model: "fake-large"))
    }
    let after = try XCTUnwrap(receiver.tab(id))
    XCTAssertEqual([before.agent, after.agent], ["claude", "codex"])
    XCTAssertEqual([before.agentState, after.agentState], ["idle", "idle"])
  }

  func testAnAgentSwitchedInTheMiddleOfItsWorkIsFollowed() throws {
    try useFakeCLIs()
    try serve(main: [.terminal(cwd: TestScratch.caseDir.path, id: 1)])
    try session.harnessConfigStore.setGlobalFallbackPriority(
      [Support.fake(.claude), Support.fake(.codex)])
    let opened = try XCTUnwrap(
      session.launchHarnessTab(workspaceIndex: 0, cwd: nil, firstInput: "!permission deploy"))
    let tab = try tab(opened.tabId)
    pumpMain(until: { hub(of: tab)?.currentInquiry != nil }, "確認待ちにならない")
    let tabHub = try XCTUnwrap(hub(of: tab))
    try tabHub.answer(
      inquiryId: XCTUnwrap(tabHub.currentInquiry).id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: tabHub, atLeast: 1)

    var working: TabAgentStatus?
    try receiver.assertFollows("作業中の自動の切り替え") {
      tabHub.submitHuman("!prompt-error-on claude/fake-small -32003 {}\n!hang")
      working = tab.agentStatus
      pumpMain(until: { tabHub.rootSession.kind == .codex }, "別の CLI に切り替わらない")
      nextTurn()
    }

    let row = try XCTUnwrap(receiver.tab(tab.id))
    XCTAssertEqual([row.agent, row.agentState], ["codex", "working"])
    XCTAssertEqual(tab.agentStatus, working, "前提: 状態は変わらない")
  }

  func testAConversationSentFromHomeIsFollowed() throws {
    try useFakeCLIs()
    try serve(main: [.terminal(cwd: TestScratch.caseDir.path, id: 1)])
    let home = try XCTUnwrap(session.store.home).tab
    XCTAssertNil(receiver.tab(home.id), "会話を始めていない Home のタブは出さない")
    session.select(.tab(home), inWorkspaceAt: try XCTUnwrap(session.store.homeIndex))

    try receiver.assertFollows("Home から始める") {
      XCTAssertTrue(session.submitFreshFirstInput(.composer("!say hello"), for: home))
      pumpMain(until: { hub(of: home) != nil }, "会話がつながらない")
    }

    XCTAssertEqual(receiver.tab(home.id)?.agent, "claude")
    let next = try XCTUnwrap(session.store.home).tab
    XCTAssertNil(receiver.tab(next.id))
  }

  func testASavedConversationKnowsItsAgentBeforeItWakes() throws {
    try useFakeCLIs()
    try serve(main: [.terminal(cwd: TestScratch.caseDir.path, id: 1)])
    let index = try XCTUnwrap(session.workspaces.firstIndex { $0.id == ids.other })
    let opened = try XCTUnwrap(
      session.launchHarnessTab(workspaceIndex: index, cwd: nil, firstInput: "!say hello"))
    let first = try tab(opened.tabId)
    pumpMain(until: { hub(of: first) != nil }, "会話がつながらない")
    Support.waitForOutcomes(in: try XCTUnwrap(hub(of: first)), atLeast: 1)
    let conversation = first.harnessBody?.conversationId
    disconnect()
    end(session)

    try start()

    let tab = try XCTUnwrap(
      session.store.allTabs().map(\.tab).first { $0.harnessBody?.conversationId == conversation })
    let row = try XCTUnwrap(receiver.tab(tab.id))
    XCTAssertEqual(row.agent, "claude")
    XCTAssertNil(row.agentState)
    XCTAssertTrue(row.dormant)

    try receiver.assertFollows("会話を起こす") { session.switchWorkspace(to: index) }
    XCTAssertEqual(receiver.tab(tab.id)?.dormant, false)
  }
}
