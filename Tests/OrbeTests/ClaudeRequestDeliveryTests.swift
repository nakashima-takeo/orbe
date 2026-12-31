import Foundation
import OrbeRemoteWire
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class ClaudeRequestDeliveryTests: OrbeTestCase {
  private typealias Support = HarnessEngineTestSupport

  private(set) var session: SessionController!
  private(set) var clock: ManualClock!
  private(set) var mac: RemoteMac!
  private(set) var phone: WireClient!
  private(set) var receiver: RemoteStateReceiver!
  private var wire: ControlWire!
  private(set) var tabTerminals = TabTerminalsFake()
  private var clients: [WireClient] = []

  override func setUpWithError() throws {
    try super.setUpWithError()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    XCTAssertTrue(
      WorkspacePersistence.save(
        WorkspacesFile(
          version: WorkspacePersistence.version, activeWorkspace: 0,
          workspaces: [
            WorkspaceState(
              name: "main", rootPath: "/tmp", activeTab: 0, tabs: [.terminal(cwd: "/tmp", id: 1)])
          ])))
    mac = RemoteMac(server: .shared)
    phone = try mac.signIn(mac.register())
    try openOrbe()
  }

  override func tearDown() {
    closeOrbe()
    mac?.stop()
    (mac, phone) = (nil, nil)
    super.tearDown()
  }

  private func openOrbe(running: [RunningTerminal]? = nil) throws {
    clock = ManualClock()
    tabTerminals = TabTerminalsFake()
    tabTerminals.isListing = running != nil
    session = SessionController(terminals: tabTerminals, clock: clock.makeTimers().clock)
    session.connect(mac.access)
    session.start()
    wire = ControlWire(target: nil)
    ControlServer.shared.target = session
    if let running { tabTerminals.finishListing(running) }
    receiver = try RemoteStateReceiver(sharingServerWith: wire)
  }

  private func closeOrbe() {
    receiver?.close()
    wire?.teardown()
    clients.forEach { $0.teardown() }
    clients = []
    if let session {
      pumpMain(until: { session.requestHooks.isEmpty }, "つながっているフックが残る")
      nextTurn()
      session.beginTerminationGuard()
      Support.awaitMainVoid { await session.beginShutdownAllHarnesses().value }
      session.finalizeHarnessForTermination()
      session.flushSave()
    }
    (receiver, wire, session) = (nil, nil, nil)
  }

  func reopenOrbe() throws {
    let kept = try XCTUnwrap(tabTerminals.made.first { $0.tabId == 1 }?.kept)
    closeOrbe()
    try openOrbe(running: [
      RunningTerminal(id: TerminalID(1), title: "", workingDirectory: "/tmp", kept: kept)
    ])
  }

  func terminal() throws -> TerminalTabBody {
    try XCTUnwrap(session.controlResolveTab(1)?.terminalBody)
  }

  func notice(_ state: ProgramStatus.State, _ message: String? = nil) throws {
    try terminal().applyProgramStatus(
      ProgramStatus(state: state, app: "claude-code", message: message))
  }

  func ask(_ command: String) throws -> String {
    let id = UUID().uuidString
    try notice(.blocked, "approve Bash: \(command)")
    try terminal().raise(.raised(id, subject: command))
    return id
  }

  func connect(
    _ id: String, _ toolName: String = "Bash", _ toolInput: [String: Any] = ["command": "ls"]
  ) -> WireClient {
    let hook = connectToTheControlSocket()
    let input: [String: Any] = ["tool_name": toolName, "tool_input": toolInput]
    let params: [String: Any] = ["requestId": id, "input": input]
    hook.send(
      ["jsonrpc": "2.0", "id": 1, "method": "await_request_answer", "params": params])
    return hook
  }

  func connectToTheControlSocket() -> WireClient {
    let client = ControlWire(sharingServerWith: wire)
    clients.append(client)
    return client
  }

  func waitUntilAnswerable(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
    pumpMain(
      until: { session.openRequests.contains { $0.id == id && $0.isAnswerable } },
      "答えられるようにならない", file: file, line: line)
  }

  func hold(
    _ id: String, _ toolName: String = "Bash", _ toolInput: [String: Any] = ["command": "ls"],
    file: StaticString = #filePath, line: UInt = #line
  ) -> WireClient {
    let hook = connect(id, toolName, toolInput)
    waitUntilAnswerable(id, file: file, line: line)
    return hook
  }

  func decision(
    from hook: WireClient, file: StaticString = #filePath, line: UInt = #line
  ) throws -> [String: Any]? {
    let response = try XCTUnwrap(hook.nextResponse(file: file, line: line), file: file, line: line)
    let result = try XCTUnwrap(
      response["result"] as? [String: Any], "\(response)", file: file, line: line)
    guard let output = result["output"] as? String else {
      XCTAssertEqual(Array(result.keys), ["seq"], file: file, line: line)
      return nil
    }
    let object = try ClaudeRequestTests.object(output)
    return try XCTUnwrap(
      (object["hookSpecificOutput"] as? [String: Any])?["decision"] as? [String: Any],
      file: file, line: line)
  }

  func rows() throws -> [RemoteRequest] {
    try receiver.receive()
    try receiver.watch()
    return receiver.requests
  }

  func answer(_ answer: RemoteRequestAnswer) throws -> RemoteAnswerOutcome {
    try phone.reply(to: "answer_request", answer)
  }

  func choose(_ optionId: String, for id: String) throws -> RemoteAnswerOutcome {
    try answer(RemoteRequestAnswer(requestId: id, optionId: optionId))
  }

  func testADeviceAnswersAPermissionThatTheMacAlsoShows() throws {
    try terminal().applyReport(AgentHookReport(agent: "claude", state: "working"))
    let id = try ask("ls")
    let listed = try XCTUnwrap(rows().first)
    XCTAssertEqual([listed.requestId, listed.kind, listed.heading], [id, "permission", "ls"])
    XCTAssertEqual(listed.reason, "mac_only", "中身が届くまでは、答えられない")
    let early = try phone.call("get_request", ["requestId": id])["error"] as? [String: Any]
    XCTAssertEqual(early?["message"] as? String, "request has no content")
    XCTAssertEqual(try choose("allow_once", for: id), .notDelivered(.macOnly))

    let hook = connect(id)
    try receiver.assertFollows("中身が届く") { waitUntilAnswerable(id) }
    XCTAssertEqual(receiver.requests.map(\.answerable), [true])
    let content: RemoteRequestContent = try phone.reply(to: "get_request", ["requestId": id])
    XCTAssertEqual(content.title, "ls")

    XCTAssertEqual(try choose("allow_once", for: id), .accepted)
    XCTAssertEqual(try decision(from: hook)?["behavior"] as? String, "allow")
    XCTAssertEqual(try rows(), [], "claude の通知を待たずに、一覧から消える")
    XCTAssertEqual(try choose("allow_once", for: id), .accepted, "送り直し")
    XCTAssertEqual(
      try terminal().instructionRefusal, .busy(state: "waiting"),
      "claude が答えを受け取る前に、次の指示を入力しない")
    XCTAssertEqual(try choose("reject", for: id), .alreadyAnswered)

    try notice(.working)
    let next = try ask("pwd")
    XCTAssertEqual(try rows().map(\.requestId), [next])
  }

  func testADeviceAnswersQuestionsAndRevisesAPlan() throws {
    let question = UUID().uuidString
    let options = [["label": "赤"], ["label": "青"]]
    try notice(.blocked, "answer: 色は？ (赤 · 青)")
    try terminal().raise(.raised(question, toolName: "AskUserQuestion", subject: "色は？"))
    let asking = hold(
      question, "AskUserQuestion",
      ["questions": [["question": "色は？", "options": options] as [String: Any]]])
    XCTAssertEqual(
      try answer(
        RemoteRequestAnswer(
          requestId: question, answers: [.init(questionId: "0", optionIds: ["1"])])
      ), .accepted)
    let input = try decision(from: asking)?["updatedInput"] as? [String: Any]
    XCTAssertEqual(input?["answers"] as? [String: String], ["色は？": "青"])

    let plan = UUID().uuidString
    try notice(.working)
    try notice(.blocked, "approve plan")
    try terminal().raise(.raised(plan, toolName: "ExitPlanMode", subject: "1. 直す"))
    let planning = hold(plan, "ExitPlanMode", ["plan": "1. 直す"])
    try phone.refuses(
      "answer_request", RemoteRequestAnswer(requestId: plan, optionId: "revise"), with: -32602)
    XCTAssertEqual(try rows().map(\.requestId), [plan], "断った答えでは、待ったまま残る")
    XCTAssertEqual(
      try answer(RemoteRequestAnswer(requestId: plan, optionId: "revise", text: "分けて")), .accepted)
    XCTAssertEqual(try decision(from: planning)?["message"] as? String, "分けて")
  }

  func testOneRequestKeepsItsIdAfterReopeningAndCanStillBeAnswered() throws {
    let id = try ask("ls")
    _ = hold(id)
    try reopenOrbe()
    let row = try XCTUnwrap(rows().first)
    XCTAssertEqual(row.requestId, id)
    XCTAssertFalse(row.answerable)
    let hook = hold(id)
    XCTAssertEqual(try rows().map(\.requestId), [id])
    XCTAssertEqual(try choose("interrupt", for: id), .accepted)
    XCTAssertEqual(try decision(from: hook)?["interrupt"] as? Bool, true)
  }

  func testAWaitWithoutARequestIsShownAfterTwoSeconds() throws {
    try terminal().applyReport(AgentHookReport(agent: "claude", state: "working"))
    try notice(.blocked, "approve Bash: ls")
    XCTAssertEqual(try rows(), [])
    try receiver.assertFollows("2 秒が過ぎる") { clock.advance(by: 2) }
    XCTAssertEqual(receiver.requests.map(\.heading), ["approve Bash: ls"])
    XCTAssertEqual(receiver.requests.map(\.answerable), [false])

    let id = UUID().uuidString
    try receiver.assertFollows("確認の始まり") { try terminal().raise(.raised(id, subject: "ls")) }
    XCTAssertEqual(receiver.requests.map(\.requestId), [id])
  }

  func testAnAnsweredBackgroundRequestDoesNotReturnAsAWait() throws {
    let id = UUID().uuidString
    let message = AgentMessage(text: "Claude needs your permission", source: "notification")
    try terminal().applyReport(
      AgentHookReport(agent: "claude", state: "waiting", sessionId: "s-2", message: message))
    try terminal().raise(.raised(id, sessionId: "s-2", subject: "ls", background: "/usr/作業"))
    let hook = hold(id)
    XCTAssertEqual(
      try rows().map(\.background), [RemoteRequest.Background(cwd: "/usr/作業")])
    XCTAssertEqual(try choose("allow_once", for: id), .accepted)
    XCTAssertNotNil(try decision(from: hook))
    XCTAssertEqual(try terminal().agentState, "waiting", "その作業が終わるまで残る")
    clock.advance(by: 60)
    XCTAssertEqual(try rows(), [])
  }
}
