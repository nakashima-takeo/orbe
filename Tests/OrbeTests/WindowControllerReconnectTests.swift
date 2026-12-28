import OrbePaths
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

final class WindowControllerReconnectTests: OrbeTestCase {
  private let (front, back) = (UUID(), UUID())
  private var tabTerminals = TabTerminalsFake()

  override func tearDown() {
    tabTerminals = TabTerminalsFake()
    super.tearDown()
  }

  private func open(
    _ frontTabs: [TabState], back backTabs: [TabState] = [], terminals: HostTerminals? = nil
  ) throws -> WindowController {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(name: "front", rootPath: "/tmp", activeTab: 0, tabs: frontTabs, id: front),
        WorkspaceState(name: "back", rootPath: "/tmp", activeTab: 0, tabs: backTabs, id: back),
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    tabTerminals = TabTerminalsFake()
    tabTerminals.isListing = true
    return WindowController(window: OrbeWindowFake(), terminals: terminals ?? tabTerminals)
  }

  private func running(_ id: Int, kept: KeptTab? = nil) throws -> RunningTerminal {
    let kept = try (kept ?? KeptTab(tabId: id, workspaceId: front)).encoded()
    return RunningTerminal(id: TerminalID(id), title: nil, workingDirectory: "/tmp", kept: kept)
  }

  private func terminal(_ tabId: Int) -> TabTerminalFake? {
    tabTerminals.made.last { $0.tabId == tabId }
  }

  func testNothingStartsUntilTheListArrives() throws {
    let claude = AgentSession(command: "claude", sessionId: "s-1")
    let wc = try open([
      .terminal(cwd: "/tmp", agent: claude, id: 1), .terminal(cwd: "/tmp", id: 2),
    ])
    _ = try wc.controlConfigSet(
      key: "agent-command-claude", value: "custom-claude", scope: "global", workspaceId: nil
    ).get()
    pumpMain(until: { terminal(1)?.isInWindow == true }, "選んでいるタブの画面が出ない")
    nextTurn()
    XCTAssertEqual(tabTerminals.made.map(\.launches.count), [0, 0])
    XCTAssertNil(terminal(2)?.view, "選んでいないタブの画面を作っている")
    XCTAssertFalse(wc.current.activated)
    XCTAssertEqual(wc.sessionLog.events, [], "起動する前に、会話の始まりを記録している")

    tabTerminals.finishListing()

    XCTAssertEqual(terminal(1)?.launches.count, 1)
    XCTAssertTrue(try XCTUnwrap(terminal(1)?.launches.first?.command).contains("s-1"))
    pumpMain(until: { terminal(2)?.launches.count == 1 }, "選んでいないタブが起動しない")
    XCTAssertEqual(terminal(1)?.launches.count, 1)
  }

  func testRunningTabsReturnWithTheStateTheyHadWithoutStartingAgain() throws {
    let before = try open(
      [.terminal(cwd: "/tmp", id: 1)], back: [.terminal(cwd: "/tmp", id: 2)])
    tabTerminals.finishListing()
    let job = try before.controlSpawn(
      workspaceId: back, cwd: "/tmp", command: nil, openedByJob: true
    ).get()
    let reportedAt = Date(timeIntervalSinceNow: -60)
    for (id, state) in [(1, "working"), (job, "waiting")] {
      setReportedState(
        try XCTUnwrap(before.controlResolveTab(id)), state, at: reportedAt,
        message: AgentMessage(text: "続けますか", source: "tool"), sessionId: "s-\(id)")
    }
    let slots = [1, job].map { before.controlResolveTab($0)?.terminalBody?.agentSlot }
    let running = try [1, job].map { id in
      RunningTerminal(
        id: TerminalID(id), title: "title \(id)", workingDirectory: "/private/tmp",
        kept: try XCTUnwrap(terminal(id)?.kept))
    }
    let events = before.sessionLog.events

    let stale = AgentSession(command: "claude", sessionId: "stale")
    let wc = try open(
      [.terminal(cwd: "/tmp", agent: stale, explicitTitle: "名前", id: 1)],
      back: [.terminal(cwd: "/tmp", id: 2)])
    tabTerminals.finishListing(running)

    let tabs = [1, job].map(wc.controlResolveTab)
    XCTAssertEqual(tabs.map { $0?.terminalBody?.agentSlot }, slots)
    XCTAssertEqual(tabs.map { $0?.reportedTitle }, ["title 1", "title \(job)"])
    XCTAssertEqual(tabs.map { $0?.cwd }, ["/private/tmp", "/private/tmp"])
    XCTAssertEqual(tabs.map { $0?.activated }, [true, true])
    XCTAssertEqual(tabs[0]?.explicitTitle, "名前")
    XCTAssertEqual(wc.regularWorkspaces.map { $0.tabs.map(\.id) }, [[1], [2, job]])
    XCTAssertEqual(wc.regularWorkspaces[1].selectedTab?.id, 2, "選んでいるタブが変わっている")
    XCTAssertEqual(tabs[1]?.isJobTab, true)
    XCTAssertEqual([1, job].map { terminal($0)?.reconnections }, running.map { [$0] })
    XCTAssertEqual(tabTerminals.made.map(\.launches.count), [0, 0, 0])
    XCTAssertEqual(wc.sessionLog.events, events, "つなぎ直しを、セッションログに書いている")
  }

  func testReportsAreAppliedToTheKeptStateAndAnsweredOnceTheResultIsKept() throws {
    let paths = TerminalHostPaths(stateDirectory: TestScratch.caseDir)
    let listener = try UnixSocket.listen(at: paths.socket)
    defer { close(listener) }
    let link = MainActor.assumeIsolated {
      TerminalHostLink(paths) { _ throws(TerminalHostLink.ConnectFailure) in throw .notBundled }
    }
    let terminals = HostTerminals(paths, link: link, hostState: .connected)
    let wc = try open([], terminals: terminals)
    let session = AgentSession(command: "claude", sessionId: "s-1")
    let kept = KeptTab(
      tabId: 7, workspaceId: back, agent: session,
      report: AgentReport(
        state: "working", message: nil, stateChangedAt: Date(timeIntervalSince1970: 1)))
    terminals.onListed?([try running(7, kept: kept)])
    nextTurn()
    let requests = LockedBox<[ScreenMessage]>([])
    let host = FramedConnection(
      descriptor: try UnixSocket.accept(from: listener), receiveQueue: .main, sendQueue: .main)
    host.begin(
      onFrame: { frame in
        if let request = ScreenMessage(frame) { requests.mutate { $0.append(request) } }
      }, onClose: {})
    let question = AgentMessage(text: "続けますか", source: "tool")
    var waiting = AgentHookReport(agent: "claude", state: "waiting", message: question)
    waiting.reportedAt = Date(timeIntervalSince1970: 2)
    let unsafe = AgentHookReport(agent: "claude", state: "clear", sessionId: "--unsafe")

    host.send(
      HostMessage.attached.frames + HostMessage.reports([unsafe.bytes, waiting.bytes]).frames
        + HostMessage.reports([unsafe.bytes]).frames)
    pumpMain(until: { requests.get().count { $0 == .reportsApplied } == 2 }, "1 通ごとに答える")

    XCTAssertEqual(
      wc.controlResolveTab(7)?.terminalBody?.agentSlot,
      .live(
        session: session,
        report: AgentReport(
          state: "waiting", message: question, stateChangedAt: Date(timeIntervalSince1970: 2))),
      "会話の ID が規則を満たさない報告だけを反映しない")
    let order = requests.get().compactMap { request in
      switch request {
      case .keep(let value): KeptTab(value).report?.state
      case .reportsApplied: "applied"
      default: nil
      }
    }
    XCTAssertEqual(order, ["working", "waiting", "applied", "applied"])
    host.send(HostMessage.exited(ShellExit(status: .code(0), runtime: .zero)).frames)
    pumpMain(until: { wc.controlResolveTab(7) == nil }, "後片付け: タブが閉じる")
  }

  func testAKeptValueIsReadFieldByField() throws {
    let wc = try open([.terminal(cwd: "/tmp", id: 1)])
    let kept =
      #"{"tab":"unreadable","workspace":"\#(back)","openedByJob":true,"agent":{"command":"claude"},"#
      + #""report":{"state":"working","message":3,"stateChangedAt":60}}"#

    tabTerminals.finishListing(
      [(7, kept), (8, "unreadable")].map { id, kept in
        RunningTerminal(
          id: TerminalID(id), title: nil, workingDirectory: "", kept: Data(kept.utf8))
      })

    XCTAssertEqual(wc.regularWorkspaces.map { $0.tabs.map(\.id) }, [[1, 8], [7]])
    let tab = try XCTUnwrap(wc.controlResolveTab(7))
    XCTAssertTrue(tab.isJobTab)
    XCTAssertEqual(tab.cwd, "/tmp", "フォルダーが分からないタブは、workspace のフォルダーで戻す")
    XCTAssertEqual(
      tab.terminalBody?.agentSlot,
      .live(
        session: AgentSession(command: "claude", sessionId: nil),
        report: AgentReport(
          state: "working", message: nil, stateChangedAt: Date(timeIntervalSinceReferenceDate: 60)))
    )
  }

  func testReconnectedTabsKeepTheirFoldersWhenNoProgramReportedOne() throws {
    let before = try open([
      .terminal(cwd: "/missing/1", id: 1), .terminal(cwd: "/missing/2", id: 2),
    ])
    tabTerminals.finishListing()
    pumpMain(until: { before.current.tabs.allSatisfy(\.activated) }, "選んでいないタブが起動しない")
    let running = try [1, 2].map { id in
      RunningTerminal(
        id: TerminalID(id), title: nil, workingDirectory: "",
        kept: try XCTUnwrap(terminal(id)?.kept))
    }

    let wc = try open([.terminal(cwd: "/missing/1", id: 1)])
    tabTerminals.finishListing(running)

    XCTAssertEqual(
      wc.current.tabs.map(\.cwd), ["/missing/1", "/missing/2"], "ファイルにあるタブと、預けた値から作るタブ")
  }

  func testATabWithoutAKeptAgentLosesTheConversationInTheFile() throws {
    let wc = try open([
      .terminal(cwd: "/tmp", agent: AgentSession(command: "claude", sessionId: "s-1"), id: 1)
    ])

    tabTerminals.finishListing([try running(1)])

    XCTAssertEqual(wc.controlResolveTab(1)?.terminalBody?.agentSlot, AgentSlot.none)
  }

  func testATerminalWhoseNumberIsTakenByHomeMovesToANewNumber() throws {
    let wc = try open([.terminal(cwd: "/tmp", id: 1)])
    let home = try XCTUnwrap(wc.store.home?.tab.id)
    let latest = home + 100

    tabTerminals.finishListing([
      try running(home, kept: KeptTab(tabId: home, workspaceId: back)), try running(latest),
    ])

    let moved = try XCTUnwrap(wc.regularWorkspaces[1].tabs.first)
    XCTAssertGreaterThan(moved.id, latest, "動いている端末の番号を、もう一度使っている")
    XCTAssertEqual(terminal(moved.id)?.reconnections.map(\.id), [TerminalID(home)])
    XCTAssertEqual(KeptTab(terminal(moved.id)?.kept).tabId, moved.id)
  }

  func testTerminalsKeptWithTheSameNumberReturnToSeparateTabs() throws {
    let wc = try open([.terminal(cwd: "/tmp", id: 1)])

    tabTerminals.finishListing([
      try running(1), try running(2, kept: KeptTab(tabId: 1, workspaceId: front)),
    ])

    let ids = wc.current.tabs.map(\.id)
    XCTAssertEqual(
      ids.map { terminal($0)?.reconnections.map(\.id) }, [[TerminalID(1)], [TerminalID(2)]])
    XCTAssertEqual(ids.map { KeptTab(terminal($0)?.kept).tabId }, ids)
  }

  func testATerminalReturningToTheEmptyWorkspaceInFrontIsShown() throws {
    let wc = try open([])

    tabTerminals.finishListing([try running(5)])

    pumpMain(until: { terminal(5)?.isInWindow == true }, "戻った端末の画面が出ない")
    XCTAssertEqual(wc.current.selectedTab?.id, 5)
  }

  func testTabsClosedBeforeTheListArrivesStopTheirShellsWithoutReappearing() throws {
    let wc = try open(
      [.terminal(cwd: "/tmp", id: 1), .terminal(cwd: "/tmp", id: 2)],
      back: [.terminal(cwd: "/tmp", id: 3)])
    _ = try wc.controlCloseTab(tabId: 2).get()
    _ = try wc.controlRemoveWorkspace(workspaceId: back).get()

    tabTerminals.finishListing(try [2, 3].map { try running($0) })

    XCTAssertEqual(wc.regularWorkspaces.map { $0.tabs.map(\.id) }, [[1]])
    for id in [2, 3] {
      XCTAssertEqual(terminal(id)?.reconnections.map(\.id), [TerminalID(id)])
      XCTAssertNotNil(terminal(id)?.ending)
    }
  }

  func testInputToAnUnopenedTabMakesItsScreenOutsideTheWindow() throws {
    let requests: [(method: String, params: [String: Any])] = [
      ("send_text", ["text": "ls"]), ("send_key", ["key": "enter"]),
      ("prompt_agent", ["text": "hi", "timeoutMs": 10]),
    ]
    let enter = TabTerminalFake.Input.key(ControlKey.enter)
    let unopened = Array(2...requests.count + 1)
    let wc = try open(([1] + unopened).map { .terminal(cwd: "/tmp", id: $0) })
    tabTerminals.finishListing(try ([1] + unopened).map { try running($0) })
    nextTurn()
    XCTAssertEqual(unopened.compactMap { terminal($0)?.view }, [], "開いていないタブの画面を作っている")
    let wire = ControlWire(target: nil)
    ControlServer.shared.target = wc
    defer { wire.teardown() }

    for (id, request) in zip(unopened, requests) {
      let params = request.params.merging(["tabId": id]) { $1 }
      _ = wire.request(id: id, method: request.method, params: params)
    }

    XCTAssertEqual(
      unopened.compactMap { terminal($0)?.inputs }, [[.text("ls")], [enter], [.text("hi"), enter]])
    XCTAssertEqual(
      unopened.compactMap { terminal($0)?.view }.count, unopened.count, "入力を受ける画面が無い")
    let view = try XCTUnwrap(terminal(2)?.view)
    wc.reconcileContent()
    XCTAssertEqual(wc.current.tabs[1].group.view.tabFaces.count, 1, "開いていないタブの画面を並べている")

    wc.select(1)
    pumpMain(until: { terminal(2)?.isInWindow == true }, "開いたタブの画面が出ない")
    XCTAssertTrue(terminal(2)?.view === view)
  }

  func testOnlyAPromptIsRefusedUntilTheTabCatchesUp() throws {
    let wc = try open([.terminal(cwd: "/tmp", id: 1)])
    tabTerminals.finishListing([try running(1)])
    let terminal = try XCTUnwrap(terminal(1))
    let wire = ControlWire(target: nil)
    ControlServer.shared.target = wc
    defer { wire.teardown() }
    let prompt: [String: Any] = ["tabId": 1, "text": "hi", "timeoutMs": 10]
    let enter = TabTerminalFake.Input.key(ControlKey.enter)

    terminal.isCatchingUp = true
    let refusal = wire.request(id: 1, method: "prompt_agent", params: prompt)?["error"]
    _ = wire.request(id: 2, method: "send_text", params: ["tabId": 1, "text": "ls"])
    _ = wire.request(id: 3, method: "send_key", params: ["tabId": 1, "key": "enter"])
    XCTAssertEqual((refusal as? [String: Any])?["code"] as? Int, -32000)
    XCTAssertEqual(terminal.inputs, [.text("ls"), enter])

    terminal.isCatchingUp = false
    _ = wire.request(id: 4, method: "prompt_agent", params: prompt)
    XCTAssertEqual(terminal.inputs.dropFirst(2), [.text("hi"), enter])
  }

  func testWorkWaitingForTheListBeginsOnceTheTabsCatchUp() throws {
    let wc = try open([.terminal(cwd: "/tmp", id: 1)])
    var begun: [Int] = []
    wc.whenListed { begun.append(self.tabTerminals.made[0].reconnections.count) }
    XCTAssertEqual(begun, [])

    tabTerminals.finishListing([try running(1)])
    XCTAssertEqual(begun, [], "タブが追いつく前に始めている")
    tabTerminals.finishCatchingUp()
    tabTerminals.finishListing()
    tabTerminals.finishCatchingUp()

    XCTAssertEqual(begun, [1], "つなぎ直しを頼んだ後に、1 回だけ始める")
  }

  func testWorkWaitingForTheListDoesNotBeginAfterQuittingStarts() throws {
    for isListed in [false, true] {
      let wc = try open([.terminal(cwd: "/tmp", id: 1)])
      var hasBegun = false
      wc.whenListed { hasBegun = true }

      if isListed { tabTerminals.finishListing() }
      wc.beginTerminationGuard()
      if !isListed { tabTerminals.finishListing() }
      tabTerminals.finishCatchingUp()

      XCTAssertFalse(hasBegun, "一覧が届いた後に終了を始める: \(isListed)")
    }
  }
}

extension WindowControllerReconnectTests {
  func testALongMessageIsShortenedToFitTheKeptValue() throws {
    let wc = try open([.terminal(cwd: "/tmp", id: 1)])
    tabTerminals.finishListing()
    let text = String(repeating: "あ\n", count: ScreenMessage.keptLimit / 3)

    setReportedState(
      try XCTUnwrap(wc.controlResolveTab(1)), "waiting",
      message: AgentMessage(text: text, source: "tool"), sessionId: "s-1")

    let data = try XCTUnwrap(terminal(1)?.kept)
    XCTAssertLessThanOrEqual(data.count, ScreenMessage.keptLimit)
    let kept = KeptTab(data)
    XCTAssertEqual(kept.agent?.sessionId, "s-1")
    let shortened = try XCTUnwrap(kept.report?.message)
    XCTAssertFalse(shortened.text.isEmpty)
    XCTAssertTrue(text.hasPrefix(shortened.text))
    XCTAssertEqual(shortened.source, "tool")
  }

  func testTheKeptValueFitsTheLimitWhicheverItemIsLong() throws {
    let long = String(repeating: "あ", count: ScreenMessage.keptLimit)
    func kept(
      state: String = "working", source: String? = nil, command: String = "claude",
      cwd: String = "/tmp"
    ) throws -> KeptTab {
      let report = AgentReport(
        state: state, message: AgentMessage(text: "text", source: source), stateChangedAt: Date())
      let data = try KeptTab(
        tabId: 1, workspaceId: front, cwd: cwd, openedByJob: true,
        agent: AgentSession(command: command, sessionId: "s-1"), report: report
      ).encoded()
      XCTAssertLessThanOrEqual(data.count, ScreenMessage.keptLimit)
      return KeptTab(data)
    }

    for value in [try kept(state: long), try kept(source: long), try kept(cwd: long)] {
      XCTAssertEqual(value.agent?.sessionId, "s-1", "ほかの項目が長いときに、会話の ID を失っている")
    }
    let withoutAgent = try kept(command: long)
    XCTAssertEqual(withoutAgent.tabId, 1)
    XCTAssertEqual(withoutAgent.workspaceId, front)
    XCTAssertEqual(withoutAgent.openedByJob, true)
  }
}
