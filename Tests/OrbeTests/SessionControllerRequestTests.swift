import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class SessionControllerRequestTests: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport

  private(set) var session: SessionController!
  private(set) var receiver: RemoteStateReceiver!
  private(set) var mac: RemoteMac!
  private(set) var phone: WireClient!
  private var wire: ControlWire!

  override func setUpWithError() throws {
    try super.setUpWithError()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    try Support.stageBundledOrbeMcp()
    var global = SettingsLayer()
    for kind in [HarnessAgentKind.claude, .codex] {
      global[SettingKeys.harnessAdapterCommand(for: kind)] =
        "'\(HarnessTestSupport.fakeACPPath)' --cli-style \(kind.rawValue) --steering"
    }
    SettingsPersistence.saveGlobal(global)
    let folder = TestScratch.caseDir.path
    XCTAssertTrue(
      WorkspacePersistence.save(
        WorkspacesFile(
          version: WorkspacePersistence.version, activeWorkspace: 0,
          workspaces: [
            WorkspaceState(
              name: "main", rootPath: folder, activeTab: 0, tabs: [.terminal(cwd: folder, id: 1)])
          ])))
    mac = RemoteMac()
    phone = try mac.signIn(mac.register())
    try openOrbe()
  }

  override func tearDown() {
    closeOrbe()
    mac?.stop()
    (mac, phone) = (nil, nil)
    super.tearDown()
  }

  private func openOrbe() throws {
    session = SessionController(terminals: TabTerminalsFake())
    session.start()
    try session.harnessConfigStore.setGlobalFallbackPriority(
      [Support.fake(.claude), Support.fake(.codex)])
    wire = ControlWire(target: nil)
    ControlServer.shared.target = session
    mac.server.target = session
    receiver = try RemoteStateReceiver(sharingServerWith: wire)
  }

  private func closeOrbe() {
    receiver?.close()
    wire?.teardown()
    if let session {
      session.beginTerminationGuard()
      Support.awaitMainVoid { await session.beginShutdownAllHarnesses().value }
      session.finalizeHarnessForTermination()
      session.flushSave()
    }
    (receiver, wire, session) = (nil, nil, nil)
  }

  func reopenOrbe() throws {
    closeOrbe()
    try openOrbe()
  }

  func hub(of tab: WorkspaceTab) throws -> HarnessHub {
    let live = { () -> HarnessHub? in
      if case .live(let hub) = tab.harnessBody?.binding { hub } else { nil }
    }
    pumpMain(until: { live() != nil }, timeout: Support.timeout, "会話がつながらない")
    return try XCTUnwrap(live())
  }

  func converse(
    _ lines: String..., waitingFor count: Int = 1
  ) throws -> (tab: WorkspaceTab, hub: HarnessHub) {
    let opened = try XCTUnwrap(
      session.launchHarnessTab(
        workspaceIndex: 0, cwd: nil, firstInput: lines.joined(separator: "\n")))
    let tab = try XCTUnwrap(session.controlResolveTab(opened.tabId))
    let hub = try hub(of: tab)
    pumpMain(until: { hub.inquiries.count == count }, timeout: Support.timeout, "答えを待たない")
    return (tab, hub)
  }

  static func ask(_ questions: [[String: Any]]? = nil) throws -> String {
    let question: [String: Any] = [
      "question": "どちらの案で進めますか\n理由も教えてください", "header": "方式", "multiSelect": false,
      "options": [["label": "案 A", "description": "速い"], ["label": "案 B", "description": ""]],
    ]
    return try Support.toolLine("AskUserQuestion", ["questions": questions ?? [question]])
  }

  static func permission(_ toolCall: [String: Any]) throws -> String {
    let json = try JSONSerialization.data(withJSONObject: toolCall, options: [.sortedKeys])
    return "!permission-call \(try XCTUnwrap(String(bytes: json, encoding: .utf8)))"
  }

  func rows() throws -> [RemoteRequest] {
    try receiver.receive()
    try receiver.watch()
    return receiver.requests
  }

  func content(_ id: String) throws -> RemoteRequestContent {
    try phone.reply(to: "get_request", ["requestId": id])
  }

  func answer(
    _ answer: RemoteRequestAnswer, from device: WireClient? = nil
  ) throws -> RemoteAnswerOutcome {
    try (device ?? phone).reply(to: "answer_request", answer)
  }

  func choose(
    _ optionId: String, for id: String, from device: WireClient? = nil
  ) throws -> RemoteAnswerOutcome {
    try answer(RemoteRequestAnswer(requestId: id, optionId: optionId), from: device)
  }

  func said(_ text: String, in hub: HarnessHub) -> Bool {
    Support.messages(in: hub, sessionId: "s1").contains(text)
  }

  func testADeviceAnswersEveryQuestionAtOnce() throws {
    let colors: [String: Any] = [
      "question": "色を選んでください", "header": "色", "multiSelect": true,
      "options": ["赤", "青", "緑"].map { ["label": $0, "description": ""] },
    ]
    let reason: [String: Any] = [
      "question": "理由を書いてください", "header": "理由", "multiSelect": false,
      "options": [] as [[String: String]],
    ]
    let (tab, hub) = try converse(Self.ask([colors, reason]))
    let row = try XCTUnwrap(rows().first)
    XCTAssertEqual(
      row,
      RemoteRequest(
        requestId: hub.inquiries[0].id, tabId: tab.id, job: nil, agent: "claude",
        kind: "question", heading: "色を選んでください",
        raisedAt: RemoteTimestamp(hub.inquiries[0].raisedAt), answerable: true, reason: nil))
    let content = try content(row.requestId)
    XCTAssertEqual(content.kind, "question")
    XCTAssertEqual(
      content.questions,
      [
        RemoteRequestContent.Question(
          questionId: "0", header: "色", question: "色を選んでください", multiSelect: true,
          freeText: true, options: RemoteRequestContent.options("赤", "青", "緑")),
        RemoteRequestContent.Question(
          questionId: "1", header: "理由", question: "理由を書いてください", multiSelect: false,
          freeText: true, options: []),
      ])
    XCTAssertEqual(
      content.choices, [.init(optionId: "interrupt", label: "中断", kind: "interrupt")])

    let answers: [RemoteRequestAnswer.Answer] = [
      .init(questionId: "1", optionIds: [], text: "好きな色 "),
      .init(questionId: "0", optionIds: ["2", "0"], text: "白"),
    ]
    XCTAssertEqual(
      try answer(RemoteRequestAnswer(requestId: row.requestId, answers: answers)), .accepted)

    XCTAssertTrue(
      hub.entries(forSession: "s1").contains(
        .userAnswered(question: "q1", answers: ["赤, 緑, 白", "好きな色"])))
    Support.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertEqual(try rows(), [])
  }

  func testAnAnswerThatDoesNotFitIsRefusedAndTheRequestStays() throws {
    let single: [String: Any] = [
      "question": "1", "header": "1", "multiSelect": false,
      "options": ["A", "B"].map { ["label": $0, "description": ""] },
    ]
    let multiple = single.merging(["question": "2", "multiSelect": true]) { $1 }
    let (_, hub) = try converse(Self.ask([single, multiple]))
    let id = hub.inquiries[0].id
    let second = ["questionId": "1", "optionIds": ["0"]] as [String: Any]
    let answers: [String: [[String: Any]]] = [
      "問いが足りない": [second],
      "同じ問いに 2 回": [second, second],
      "無い問い": [second, ["questionId": "2", "optionIds": ["0"]]],
      "無い選択肢": [second, ["questionId": "0", "optionIds": ["2"]]],
      "単一選択に 2 つ": [second, ["questionId": "0", "optionIds": ["0", "1"]]],
      "選択肢と文": [second, ["questionId": "0", "optionIds": ["0"], "text": "x"]],
      "空白だけの文": [
        ["questionId": "0", "optionIds": ["0"]],
        ["questionId": "1", "optionIds": ["0"], "text": " \n"],
      ],
      "知らない項目": [
        ["questionId": "0", "optionIds": ["0"]],
        ["questionId": "1", "optionIds": ["0"], "txt": "x"],
      ],
      "答えが無い": [second, ["questionId": "0", "optionIds": [String]()]],
    ]
    var cases = answers.mapValues { ["requestId": id, "answers": $0] as [String: Any] }
    cases["どちらも無い"] = ["requestId": id]
    cases["両方"] = ["requestId": id, "optionId": "interrupt", "answers": [second]]
    cases["無い答え"] = ["requestId": id, "optionId": "cli:allow"]
    for (label, params) in cases {
      let response = phone.request(id: 1, method: "answer_request", params: params)
      let error = response?["error"] as? [String: Any]
      XCTAssertEqual(error?["code"] as? Int, -32602, "\(label): \(response ?? [:])")
    }
    XCTAssertEqual(hub.inquiries.map(\.id), [id])
    XCTAssertEqual(try rows().map(\.requestId), [id])
  }

  func testAPermissionIsAnsweredOnlyOnce() throws {
    let tablet = try mac.signIn(mac.register(RemoteDevice(name: "iPad")))
    let (_, hub) = try converse("!permission swift test")
    let row = try XCTUnwrap(rows().first)
    XCTAssertEqual([row.kind, row.heading], ["permission", "swift test"])
    let content = try content(row.requestId)
    XCTAssertEqual(content.title, "swift test")
    XCTAssertEqual(
      content.choices,
      [
        .init(optionId: "cli:allow", label: "Allow", kind: "allow_once"),
        .init(optionId: "cli:reject", label: "Reject", kind: "reject"),
        .init(optionId: "interrupt", label: "中断", kind: "interrupt"),
      ])

    XCTAssertEqual(try choose("cli:allow", for: row.requestId), .accepted)
    XCTAssertEqual(try choose("cli:allow", for: row.requestId), .accepted, "送り直し")
    XCTAssertEqual(try choose("cli:reject", for: row.requestId), .alreadyAnswered, "違う答え")
    XCTAssertEqual(
      try choose("cli:allow", for: row.requestId, from: tablet), .alreadyAnswered, "別のデバイス")

    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(Support.messages(in: hub, sessionId: "s1"), "permission: allow")
    try phone.refuses("get_request", ["requestId": row.requestId], with: -32004)
  }
}
