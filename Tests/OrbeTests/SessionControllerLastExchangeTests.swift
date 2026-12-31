import Foundation
import OrbeSessionLog
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

final class SessionControllerLastExchangeTests: OrbeTestCase {
  private var tabTerminals = TabTerminalsFake()
  private var session: SessionController?
  private var wire: ControlWire?

  override func setUp() {
    super.setUp()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
  }

  override func tearDown() {
    disconnect()
    super.tearDown()
  }

  private func disconnect() {
    wire?.teardown()
    (wire, session) = (nil, nil)
  }

  private func save(_ tabs: [TabState], hidden: [TabState] = []) {
    XCTAssertTrue(
      WorkspacePersistence.save(
        WorkspacesFile(
          version: WorkspacePersistence.version, activeWorkspace: 0,
          workspaces: [
            WorkspaceState(name: "main", rootPath: "/tmp", activeTab: 0, tabs: tabs),
            WorkspaceState(name: "hidden", rootPath: "/tmp", activeTab: 0, tabs: hidden),
          ])))
  }

  @discardableResult
  private func start(isListing: Bool = false) -> SessionController {
    disconnect()
    tabTerminals = TabTerminalsFake()
    tabTerminals.isListing = isListing
    let session = SessionController(terminals: tabTerminals)
    session.start()
    wire = ControlWire(target: nil)
    ControlServer.shared.target = session
    self.session = session
    return session
  }

  private func deliver(_ reports: [TerminalReport], to tabId: Int) throws {
    let terminal = try XCTUnwrap(tabTerminals.made.last { $0.tabId == tabId })
    terminal.onEvent?(.agentReports(reports))
  }

  private func hook(
    _ agent: String, _ state: String, _ sessionId: String?, message: AgentMessage? = nil,
    turn: String? = nil, prompt: String? = nil, response: String? = nil,
    questions: [AgentHookReport.Question]? = nil
  ) -> TerminalReport {
    .hook(
      AgentHookReport(
        agent: agent, state: state, sessionId: sessionId, message: message, turnId: turn,
        prompt: prompt, response: response, questions: questions
      ).bytes)
  }

  private func notice(_ app: String, _ state: ProgramStatus.State) -> TerminalReport {
    .programStatus(ProgramStatus(state: state, kind: .question, app: app), receivedAt: Date())
  }

  private func answered(_ sessionId: String, _ prompt: String, _ response: String)
    -> [TerminalReport]
  {
    [
      hook("claude", "working", sessionId, turn: prompt, prompt: prompt),
      hook("claude", "done", sessionId, turn: prompt, response: response),
    ]
  }

  private func read(_ tabId: Int) throws -> NSDictionary {
    let response = wire?.request(id: 1, method: "read_conversation", params: ["tabId": tabId])
    var result = try XCTUnwrap(response?["result"] as? [String: Any], "\(response ?? [:])")
    XCTAssertNotNil(result.removeValue(forKey: "seq"))
    return result as NSDictionary
  }

  private func refusal(_ tabId: Int, to method: String = "read_conversation") -> String? {
    let response = wire?.request(id: 1, method: method, params: ["tabId": tabId])
    let error = response?["error"] as? [String: Any]
    return error.map { "\($0["code"] ?? "") \($0["message"] ?? "")" }
  }

  private func passage(_ text: String) -> NSDictionary { ["text": text, "truncated": false] }

  private func response(_ text: String, answersPrompt: Bool = true) -> NSDictionary {
    ["text": text, "truncated": false, "answersPrompt": answersPrompt]
  }

  private func hasExchange(_ sessionId: String) throws -> Bool {
    let conversation = try XCTUnwrap(
      SessionEvent.Agent(command: "claude", sessionId: sessionId))
    return try session?.lastExchanges.exchange(of: conversation) != nil
  }

  func testAConversationIsReadWithoutChangingTheTab() throws {
    save([.terminal(cwd: "/tmp", id: 1), .terminal(cwd: "/tmp", id: 2)])
    let session = start()
    XCTAssertEqual(refusal(1), "-32000 tab has no agent")
    XCTAssertEqual(refusal(9), "-32004 tab not found")

    try deliver([hook("claude", "idle", "s-1")], to: 2)
    XCTAssertEqual(try read(2), [:])

    try deliver(answered("s-1", "1. 直す\n2. `a`", "# 結果\n\n| a |\n|---|\n\tb"), to: 2)
    XCTAssertEqual(
      try read(2),
      [
        "prompt": passage("1. 直す\n2. `a`"), "response": response("# 結果\n\n| a |\n|---|\n\tb"),
      ])

    try deliver([hook("claude", "working", "s-1", turn: "2", prompt: "次")], to: 2)
    let exchange: NSDictionary = [
      "prompt": passage("次"),
      "response": response("# 結果\n\n| a |\n|---|\n\tb", answersPrompt: false),
    ]
    XCTAssertEqual(try read(2), exchange)
    XCTAssertEqual(session.activeTab?.id, 1)
    XCTAssertEqual(session.controlResolveTab(2)?.agentState, "working")
  }

  func testADormantTabIsReadWithoutStartingIt() throws {
    save(
      [.terminal(cwd: "/tmp", id: 1)],
      hidden: [
        .terminal(cwd: "/tmp", agent: AgentSession(command: "claude", sessionId: "s-1"), id: 2)
      ])
    start().lastExchanges.record(
      answered("s-1", "直して", "済み").compactMap {
        guard case .hook(let bytes) = $0 else { return nil }
        return AgentHookReport(bytes).flatMap(ExchangeReport.init)
      })

    let session = start()

    XCTAssertEqual(
      try read(2), ["prompt": passage("直して"), "response": response("済み")])
    XCTAssertEqual(refusal(2, to: "get_tab_text"), "-32000 tab is dormant (no screen)")
    XCTAssertEqual(session.controlResolveTab(2)?.activated, false)
  }

  func testAConversationIsForgottenWhenTheLastTabWithItCloses() throws {
    save([1, 2, 3, 4].map { .terminal(cwd: "/tmp", id: $0) })
    let session = start()
    for (tabId, sessionId) in [(1, "s-1"), (2, "s-1"), (3, "s-3"), (4, "s-4")] {
      session.select(try XCTUnwrap(session.controlResolveTab(tabId)))
      try deliver(answered(sessionId, "直して", "済み"), to: tabId)
    }

    _ = session.controlCloseTab(tabId: 1)
    XCTAssertTrue(try hasExchange("s-1"), "別のタブが持っている")
    _ = session.controlCloseTab(tabId: 2)
    XCTAssertFalse(try hasExchange("s-1"))
    _ = session.controlCloseTab(tabId: 3)
    XCTAssertFalse(try hasExchange("s-3"))
    XCTAssertTrue(try hasExchange("s-4"))

    session.closeWorkspace(0, origin: .gesture)
    XCTAssertFalse(try hasExchange("s-4"))
  }

  func testLeftoversAreForgottenOnceTheRunningTabsAreKnown() throws {
    save([.terminal(cwd: "/tmp", id: 1)])
    let recorded = ["s-1", "s-2", "s-3"]
    func record() throws {
      let session = start()
      session.lastExchanges.record(
        recorded.compactMap {
          ExchangeReport(
            AgentHookReport(agent: "claude", state: "working", sessionId: $0, prompt: "直して"))
        })
      XCTAssertEqual(try recorded.filter(hasExchange), recorded)
      disconnect()
    }
    let dormant = TabState.terminal(
      cwd: "/tmp", agent: AgentSession(command: "claude", sessionId: "s-1"), id: 2)
    let running = RunningTerminal(
      id: TerminalID(3), title: nil, workingDirectory: "/tmp",
      kept: try KeptTab(tabId: 3, agent: AgentSession(command: "claude", sessionId: "s-2"))
        .encoded())

    try record()
    save([.terminal(cwd: "/tmp", id: 1)], hidden: [dormant])
    start(isListing: true)
    XCTAssertEqual(try recorded.filter(hasExchange), recorded, "動いている端末が、まだ分からない")
    tabTerminals.finishListing([running])
    XCTAssertEqual(try recorded.filter(hasExchange), ["s-1", "s-2"])

    try record()
    try Data("{".utf8).write(to: workspacesFile())
    start(isListing: true)
    tabTerminals.finishListing()
    XCTAssertEqual(try recorded.filter(hasExchange), recorded, "保存したタブが分からない")
  }

  func testAReportOfAnotherConversationDoesNotReplaceTheOneOfTheTab() throws {
    save([.terminal(cwd: "/tmp", id: 1)])
    start()
    try deliver(
      [
        hook("codex", "idle", "c-1"), notice("codex", .working),
        hook("codex", "working", "c-1", turn: "1", prompt: "直して"),
        hook("codex", "working", "c-2", turn: "8", prompt: "裏の指示"),
        hook("codex", "waiting", "c-2", turn: "8"),
      ], to: 1)

    XCTAssertEqual(try read(1), ["prompt": passage("直して")])

    try deliver(
      [hook("codex", "done", "c-1", turn: "1", response: "済み"), notice("codex", .done)], to: 1)
    XCTAssertEqual(try read(1), ["prompt": passage("直して"), "response": response("済み")])
  }

  func testAPromptAddedWhileRunningIsAnsweredWhenTheCLISaysItIsDone() throws {
    save([.terminal(cwd: "/tmp", id: 1)])
    start()
    try deliver(
      [
        hook("claude", "working", "s-1", turn: "1", prompt: "a"),
        hook("claude", "working", "s-1", turn: "1", prompt: "b"),
        hook("claude", "done", "s-1", turn: "1", response: "r"),
      ], to: 1)
    XCTAssertEqual(
      try read(1), ["prompt": passage("b"), "response": response("r", answersPrompt: false)])

    try deliver([notice("claude-code", .done)], to: 1)

    XCTAssertEqual(try read(1), ["prompt": passage("b"), "response": response("r")])
  }

  func testTheQuestionsOfAgyAreReadOnlyWhileTheyAreAwaited() throws {
    save([.terminal(cwd: "/tmp", id: 1)])
    start()
    let color = AgentHookReport.Question(
      question: "色は？", options: ["赤", "青"], multiSelect: false)
    let fruit = AgentHookReport.Question(
      question: "果物は？", options: ["りんご", "みかん"], multiSelect: true)
    let app = try XCTUnwrap(AgentCatalog.profile("agy")).programStatus.app
    let asked: NSDictionary = [
      "prompt": passage("聞いて"),
      "questions": [
        ["question": "色は？", "options": ["赤", "青"], "multiSelect": false],
        ["question": "果物は？", "options": ["りんご", "みかん"], "multiSelect": true],
      ],
    ]

    try deliver(
      [
        hook("agy", "working", "a-1", prompt: "聞いて"), notice(app, .working),
        hook(
          "agy", "waiting", "a-1", message: AgentMessage(text: "色は？", source: "tool"),
          questions: [color, fruit]), notice(app, .blocked),
      ], to: 1)
    XCTAssertEqual(try read(1), asked)

    let kept = try XCTUnwrap(tabTerminals.made.last { $0.tabId == 1 }?.kept)
    start(isListing: true)
    tabTerminals.finishListing([
      RunningTerminal(id: TerminalID(1), title: nil, workingDirectory: "/tmp", kept: kept)
    ])
    XCTAssertEqual(try read(1), asked, "開き直しても、待っている間は返す")

    try deliver([hook("agy", "working", "a-1", prompt: "聞いて"), notice(app, .working)], to: 1)
    XCTAssertEqual(try read(1), ["prompt": passage("聞いて")])
  }

  func testAnExchangeIsRecordedBeforeTheStateIsHandedToTheTerminalHost() throws {
    save([.terminal(cwd: "/tmp", id: 1)])
    let session = start()
    var statesWhenRecorded: [String?] = []
    session.onChange = { [weak self] change in
      guard case .tab(.exchangesReported, let tab) = change else { return }
      XCTAssertEqual(try? self?.hasExchange("s-1"), true)
      statesWhenRecorded.append(tab.agentState)
    }

    try deliver(answered("s-1", "直して", "済み"), to: 1)

    XCTAssertEqual(statesWhenRecorded, [nil])
    XCTAssertEqual(session.controlResolveTab(1)?.agentState, "done")
  }

  func testTheReasonIsGivenWhenTheRecordCannotBeUsed() throws {
    save([.terminal(cwd: "/tmp", id: 1)])
    let blocked = TestScratch.caseDir.appendingPathComponent("file")
    try Data().write(to: blocked)
    LastExchangeStore.folderOverride = blocked.appendingPathComponent("last-exchanges")
    let session = start()

    try deliver(answered("s-1", "直して", "済み"), to: 1)

    XCTAssertEqual(session.controlResolveTab(1)?.agentState, "done", "状態は、記録に左右されない")
    XCTAssertEqual(
      refusal(1),
      "-32000 conversation unavailable: the database folder cannot be created")
  }
}
