import Foundation
import OrbeSessionLog
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class QueuedInstructionTests: OrbeTestCase {
  private typealias Ending = (name: String, reports: [TerminalReport])

  @MainActor
  private struct Obstacle {
    let name: String
    var completes = QueuedInstructionTests.completes
    var release = TerminalEvent.inputReady
    var set: (TabTerminalFake, Bool) -> Void = { _, _ in }
  }

  static let begins = [
    hook("working"), TerminalReport.programStatus(status(.working), receivedAt: nil),
  ]
  static let completes = [
    hook("done", response: "済み"), TerminalReport.programStatus(status(.done), receivedAt: nil),
  ]

  let enter = TabTerminalFake.Input.key(ControlKey.enter)
  private let sound = SoundPlayerFake()
  private var tabTerminals = TabTerminalsFake()
  private(set) var session: SessionController!

  override func setUp() {
    super.setUp()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
  }

  override func tearDown() {
    session = nil
    super.tearDown()
  }

  static func hook(
    _ state: String, _ sessionId: String? = "s-1", response: String? = nil, hasFailed: Bool = false
  ) -> TerminalReport {
    .hook(
      AgentHookReport(
        agent: "claude", state: state, sessionId: sessionId, response: response,
        hasFailed: hasFailed
      ).bytes)
  }

  static func status(
    _ state: ProgramStatus.State, app: String = "claude-code"
  ) -> ProgramStatus {
    ProgramStatus(state: state, app: app)
  }

  func start(
    _ tabs: [TabState] = [.terminal(cwd: "/tmp", id: 1)], running: [RunningTerminal]? = nil
  ) {
    session = nil
    tabTerminals = TabTerminalsFake()
    tabTerminals.isListing = running != nil
    XCTAssertTrue(
      WorkspacePersistence.save(
        WorkspacesFile(
          version: WorkspacePersistence.version, activeWorkspace: 0,
          workspaces: [WorkspaceState(name: "main", rootPath: "/tmp", activeTab: 0, tabs: tabs)])))
    session = SessionController(
      terminals: tabTerminals, soundPlayer: sound, presence: UserPresenceFake().presence)
    session.start()
    if let running { tabTerminals.finishListing(running) }
  }

  func terminal(_ id: Int = 1) throws -> TabTerminalFake {
    try XCTUnwrap(tabTerminals.made.last { $0.tabId == id })
  }

  func deliver(_ reports: [TerminalReport], to id: Int = 1) throws {
    try terminal(id).onEvent?(.agentReports(reports))
  }

  func conversation(
    _ sessionId: String = "s-1", of agent: String = "claude"
  ) throws -> QueuedConversation {
    .terminal(try XCTUnwrap(SessionEvent.Agent(command: agent, sessionId: sessionId)))
  }

  func queue(_ texts: String..., for conversation: QueuedConversation) throws {
    for text in texts {
      try session.queuedInstructions.append(
        QueuedInstruction(id: UUID(), text: text), to: conversation)
    }
  }

  func queued(_ conversation: QueuedConversation) -> [String] {
    session.queuedInstructions.instructions(of: conversation).map(\.text)
  }

  func testEachCompletedTurnSendsOneInstructionInsteadOfANotice() throws {
    start()
    let conversation = try conversation()
    try deliver(Self.begins)
    try queue("1 つ目", "2 つ目", for: conversation)

    try deliver(Self.completes)
    XCTAssertEqual(try terminal().inputs, [.text("1 つ目"), enter])
    XCTAssertEqual(queued(conversation), ["2 つ目"])
    XCTAssertEqual(session.controlResolveTab(1)?.agentState, "idle")

    try deliver(Self.begins + Self.completes)
    XCTAssertEqual(try terminal().inputs, [.text("1 つ目"), enter, .text("2 つ目"), enter])
    XCTAssertEqual(queued(conversation), [])
    XCTAssertEqual(sound.played.count, 0)

    try deliver(Self.begins + Self.completes)
    XCTAssertEqual(try terminal().inputs.count, 4)
    XCTAssertEqual(sound.played.count, 1, "予約が無い完了は知らせる")
  }

  func testATurnThatDidNotCompleteLeavesTheInstructionForTheNextOne() throws {
    let claude: [Ending] = [
      ("質問の待ち", [Self.hook("waiting")]),
      ("許可の待ち", [.programStatus(Self.status(.blocked), receivedAt: nil)]),
      ("中断", [.programStatus(Self.status(.idle), receivedAt: nil), Self.hook("idle")]),
      (
        "API のエラー",
        [
          Self.hook("done", hasFailed: true),
          .programStatus(Self.status(.error), receivedAt: nil),
        ]
      ),
      (
        "利用上限",
        [
          .programStatus(Self.status(.error), receivedAt: nil), Self.hook("done", hasFailed: true),
        ]
      ),
    ]
    for (name, reports) in claude {
      start()
      let conversation = try conversation()
      try deliver(Self.begins)
      try queue("次", for: conversation)

      try deliver(reports)
      try terminal().onEvent?(.inputReady)
      XCTAssertEqual(try terminal().inputs, [], name)
      XCTAssertEqual(queued(conversation), ["次"], name)

      try deliver(Self.begins + Self.completes)
      XCTAssertEqual(try terminal().inputs, [.text("次"), enter], name)
    }
  }

  func testAFailureToldByTheStatusOfTheProgramIsNotACompletion() throws {
    let working = TerminalReport.programStatus(
      Self.status(.working, app: "codex"), receivedAt: nil)
    let named = TerminalReport.hook(
      AgentHookReport(agent: "codex", state: "working", sessionId: "c-1").bytes)
    for (state, inputs) in [
      (ProgramStatus.State.error, [TabTerminalFake.Input]()), (.done, [.text("次"), enter]),
    ] {
      start()
      try deliver([working, named])
      try queue("次", "その次", for: conversation("c-1", of: "codex"))
      for _ in 1...2 {
        try deliver([.programStatus(Self.status(state, app: "codex"), receivedAt: nil)])
      }
      XCTAssertEqual(try terminal().inputs, inputs, "\(state)")
    }
  }

  func testATurnWhoseBeginningIsNotReportedIsFollowedWithoutANotice() throws {
    let replies = Self.hook("done", response: "済み")
    let ends = TerminalReport.programStatus(Self.status(.done), receivedAt: nil)
    for (name, reports) in [("応答が先", [replies, ends]), ("終わりの通知が先", [ends, replies])] {
      start()
      try deliver([Self.hook("idle")])
      try deliver([.programStatus(Self.status(.working), receivedAt: nil)])
      try queue("次", for: conversation())
      let notices = sound.played.count

      for report in reports { try deliver([report]) }

      let inputs = try terminal().inputs
      XCTExpectFailure("始まりの報告が無いターンでは、送る前に完了を知らせるか、送らずに残す") {
        XCTAssertEqual(inputs, [.text("次"), enter], name)
        XCTAssertEqual(sound.played.count, notices, name)
      }
    }
  }

  func testAnInstructionRefusedOnCompletionIsSentOnceTheAgentTakesInput() throws {
    let folder = try workspacesFile().deletingLastPathComponent().path
    let returns = TerminalEvent.agentReports([
      .programStatus(Self.status(.idle), receivedAt: nil)
    ])
    let leavesInput = TerminalReport.programStatus(ProgramStatus(state: .clear), receivedAt: nil)
    let obstacles = [
      Obstacle(name: "つなぎ直し中") { $0.isCatchingUp = $1 },
      Obstacle(name: "画面を復元する途中") { $0.passesInput = !$1 },
      Obstacle(name: "シェルに戻っている", release: returns) { $0.isAtPrompt = $1 },
      Obstacle(
        name: "入力欄を離れている", completes: [leavesInput, Self.hook("done")], release: returns),
      Obstacle(name: "保存した予約を削除できない") {
        XCTAssertEqual(chmod(folder, $1 ? 0o500 : 0o700), 0)
      },
    ]
    for obstacle in obstacles {
      let name = obstacle.name
      start()
      let (conversation, terminal) = (try conversation(), try terminal())
      try deliver(Self.begins)
      try queue("1 つ目", "2 つ目", for: conversation)
      obstacle.set(terminal, true)

      try deliver(obstacle.completes)
      terminal.onEvent?(.inputReady)
      XCTAssertEqual(terminal.inputs, [], name)
      XCTAssertEqual(queued(conversation), ["1 つ目", "2 つ目"], name)

      session.controlResolveTab(1)?.consumeDoneState()
      obstacle.set(terminal, false)
      for _ in 1...2 { terminal.onEvent?(obstacle.release) }
      XCTAssertEqual(terminal.inputs, [.text("1 つ目"), enter], name)
      XCTAssertEqual(queued(conversation), ["2 つ目"], name)

      try deliver(Self.begins + Self.completes)
      XCTAssertEqual(queued(conversation), [], name)
    }
  }

  func testTheQueueContinuesAfterReopeningWithoutRepeating() throws {
    func reopen() throws {
      let kept = try XCTUnwrap(terminal().kept)
      start(
        running: [
          RunningTerminal(id: TerminalID(1), title: nil, workingDirectory: "/tmp", kept: kept)
        ])
    }
    start()
    let conversation = try conversation()
    try deliver(Self.begins)
    try queue("1 つ目", "2 つ目", for: conversation)

    try reopen()
    try terminal().onEvent?(.inputReady)
    XCTAssertEqual(try terminal().inputs, [], "実行中")

    try terminal().isCatchingUp = true
    try deliver(Self.completes)
    XCTAssertEqual(try terminal().inputs, [], "閉じている間の完了が届いた")
    try reopen()
    for _ in 1...2 { try terminal().onEvent?(.inputReady) }
    XCTAssertEqual(try terminal().inputs, [.text("1 つ目"), enter], "つなぎ直しの途中で閉じた")

    try reopen()
    try terminal().onEvent?(.inputReady)
    XCTAssertEqual(try terminal().inputs, [], "送った直後に閉じた")

    try deliver(Self.begins + [Self.hook("done", hasFailed: true)])
    try deliver([.programStatus(Self.status(.error), receivedAt: nil)])
    try reopen()
    try terminal().onEvent?(.inputReady)
    XCTAssertEqual(try terminal().inputs, [], "失敗した後に閉じた")
    XCTAssertEqual(queued(conversation), ["2 つ目"])

    try deliver(Self.begins + Self.completes)
    XCTAssertEqual(try terminal().inputs, [.text("2 つ目"), enter])
    XCTAssertEqual(queued(conversation), [])
  }

  func testTheQueueIsForgottenOnceNoTabHasTheConversation() throws {
    let endings: [(name: String, end: () throws -> Void)] = [
      ("会話の終わり", { try self.deliver([Self.hook("clear")]) }),
      ("別の会話への切り替え", { try self.deliver([Self.hook("idle", "s-3")]) }),
      ("エージェントの終了", { try self.terminal().onEvent?(.exitedStayingOpen) }),
    ]
    for (name, end) in endings {
      start([.terminal(cwd: "/tmp", id: 1), .terminal(cwd: "/tmp", id: 2)])
      let shared = try conversation()
      for id in 1...2 { try deliver([Self.hook("working")], to: id) }
      try queue("次", for: shared)

      try deliver([Self.hook("clear")], to: 2)
      XCTAssertEqual(queued(shared), ["次"], "別のタブが同じ会話を持っている")
      try end()
      XCTAssertEqual(queued(shared), [], name)
    }

    let dormant = TabState.terminal(
      cwd: "/tmp", agent: AgentSession(command: "claude", sessionId: "s-2"), id: 2)
    start([.terminal(cwd: "/tmp", id: 1), dormant])
    let sleeping = try conversation("s-2")
    try queue("次", for: sleeping)
    _ = session.controlCloseTab(tabId: 2)
    XCTAssertEqual(queued(sleeping), [])
  }

  func testOnlyTheQueuesOfReopenedConversationsRemain() throws {
    let dormant = TabState.terminal(
      cwd: "/tmp", agent: AgentSession(command: "claude", sessionId: "s-1"), id: 2)
    start()
    let conversations = try ["s-1", "s-2", "s-3"].map { try conversation($0) }
    for conversation in conversations { try queue("次", for: conversation) }

    start(
      [.terminal(cwd: "/tmp", id: 1), dormant],
      running: [
        RunningTerminal(
          id: TerminalID(3), title: nil, workingDirectory: "/tmp",
          kept: try KeptTab(tabId: 3, agent: AgentSession(command: "claude", sessionId: "s-2"))
            .encoded())
      ])

    XCTAssertEqual(conversations.map { queued($0) }, [["次"], ["次"], []])
  }
}
