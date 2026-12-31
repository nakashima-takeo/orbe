import Foundation
import OrbeRemoteWire
import OrbeSessionLog
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

final class SessionControllerLastExchangeTests: OrbeTestCase {
  var tabTerminals = TabTerminalsFake()
  var session: SessionController?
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

  func disconnect() {
    wire?.teardown()
    (wire, session) = (nil, nil)
  }

  func save(_ tabs: [TabState], hidden: [TabState] = []) {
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
  func start(isListing: Bool = false) -> SessionController {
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

  func deliver(_ reports: [TerminalReport], to tabId: Int) throws {
    let terminal = try XCTUnwrap(tabTerminals.made.last { $0.tabId == tabId })
    terminal.onEvent?(.agentReports(reports))
  }

  func hook(
    _ agent: String, _ state: String, _ sessionId: String?, turn: String? = nil,
    prompt: String? = nil, response: String? = nil
  ) -> TerminalReport {
    .hook(
      AgentHookReport(
        agent: agent, state: state, sessionId: sessionId, turnId: turn, prompt: prompt,
        response: response
      ).bytes)
  }

  private func notice(_ app: String, _ state: ProgramStatus.State) -> TerminalReport {
    .programStatus(ProgramStatus(state: state, kind: .question, app: app), receivedAt: Date())
  }

  func answered(_ sessionId: String, _ prompt: String, _ response: String)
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

  func hasExchange(_ sessionId: String) throws -> Bool {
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

  @MainActor
  func testADormantHarnessTabIsReadWithoutStartingIt() throws {
    let id = UUID()
    let now = Date(timeIntervalSince1970: 1_760_000_000)
    let store = HarnessConversationStore.open(pruneOnOpen: false)
    XCTAssertTrue(
      store.syncConversation(
        .init(
          conversationId: id.uuidString, cwd: "/tmp", workspaceId: UUID(),
          workspaceRootPath: "/tmp", title: "会話", createdAt: now, updatedAt: now,
          clearClosure: false,
          sessions: [
            .init(
              id: "s1", seq: 1, kind: .claude, parentId: nil, agent: nil, agentSource: nil,
              model: "fake-small", agentSessionId: "a1", startSeq: 0,
              newEntries: [
                .delivered(items: [HarnessDeliveredItem(kind: .human, summary: "", shown: "直して")]),
                .message(text: "済み"), .outcome(.completed(waits: [], reportedTo: nil, held: false)),
              ])
          ])))
    store.close()
    save(
      [.terminal(cwd: "/tmp", id: 1)],
      hidden: [.harness(cwd: "/tmp", conversationId: id, id: 2)])
    let session = start()

    XCTAssertEqual(try read(2), ["prompt": passage("直して"), "response": response("済み")])
    XCTAssertEqual(session.controlResolveTab(2)?.activated, false)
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

  @MainActor
  func testTheQuestionsOfAgyAreReadOnlyWhileTheyAreAwaited() throws {
    save([.terminal(cwd: "/tmp", id: 1)])
    start()
    let app = try XCTUnwrap(AgentCatalog.profile("agy")).programStatus.app
    let questions = [
      AgentHookReport.Question(question: "色は？", options: ["赤", "青"], multiSelect: false),
      AgentHookReport.Question(question: "果物は？", options: ["りんご", "みかん"], multiSelect: true),
    ]
    let asked = AgentHookReport(
      agent: "agy", state: "waiting", sessionId: "a-1",
      message: AgentMessage(text: "色は？", source: "tool"), questions: questions)
    let expected = [
      RemoteRequestContent.Question(
        questionId: "0", header: nil, question: "色は？", multiSelect: false, freeText: false,
        options: RemoteRequestContent.options("赤", "青")),
      RemoteRequestContent.Question(
        questionId: "1", header: nil, question: "果物は？", multiSelect: true, freeText: false,
        options: RemoteRequestContent.options("りんご", "みかん")),
    ]
    func awaited() throws -> [RemoteRequestContent.Question]? {
      let session = try XCTUnwrap(self.session)
      guard let request = session.openRequests.first else { return nil }
      return try session.controlRequest(id: request.id).get().questions
    }

    try deliver(
      [
        hook("agy", "working", "a-1", prompt: "聞いて"), notice(app, .working),
        .hook(asked.bytes), notice(app, .blocked),
      ], to: 1)
    XCTAssertEqual(try awaited(), expected)

    let kept = try XCTUnwrap(tabTerminals.made.last { $0.tabId == 1 }?.kept)
    start(isListing: true)
    tabTerminals.finishListing([
      RunningTerminal(id: TerminalID(1), title: nil, workingDirectory: "/tmp", kept: kept)
    ])
    XCTAssertEqual(try awaited(), expected, "開き直しても、待っている間は読める")

    try deliver([hook("agy", "working", "a-1", prompt: "聞いて"), notice(app, .working)], to: 1)
    XCTAssertNil(try awaited())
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
