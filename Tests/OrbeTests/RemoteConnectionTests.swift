import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class RemoteConnectionTests: OrbeTestCase {
  func makeMac(
    id: Result<UUID, POSIXError> = .success(UUID()), directory: URL = TestScratch.caseDir
  ) -> RemoteMac {
    let mac = RemoteMac(id: id, directory: directory)
    addTeardownBlock { @MainActor in mac.stop() }
    return mac
  }

  func testARegisteredDeviceReadsTheTabsOnTheSameConnection() throws {
    let mac = makeMac()
    mac.target.tabs = [["tabId": 7, "title": "claude"]]
    var device = RemoteDevice()
    device.info = try mac.offer()
    let wire = try mac.dial()
    try wire.accepts("register", device.registration())
    let reply = try device.signIn(on: wire)

    XCTAssertEqual(reply.macId, device.info?.macId)
    XCTAssertEqual(reply.macName, "書斎の Mac")
    XCTAssertEqual(
      reply.verbs,
      [
        "answer_request", "cancel_instruction", "cancel_start", "dismiss_start", "get_request",
        "get_start", "get_tab_text", "list_start_options", "list_start_sources", "list_tabs",
        "list_workspaces", "mark_read", "read_conversation", "register_push", "send_instruction",
        "start_conversation", "unregister", "watch_state",
      ])
    XCTAssertEqual(reply.now, RemoteTimestamp(RemoteMac.date))
    let tabs = try wire.call("list_tabs")["result"] as? [String: Any]
    XCTAssertEqual((tabs?["tabs"] as? [[String: Any]])?.first?["tabId"] as? Int, 7)
    XCTAssertEqual(mac.access.devices.map(\.name), ["iPhone"])
    XCTAssertEqual(mac.access.devices.first?.lastConnectedAt, RemoteTimestamp(RemoteMac.date))
  }

  func testNothingButTheHandshakeRunsBeforeAuthentication() throws {
    let mac = makeMac()
    let device = try mac.register()
    let wire = try mac.dial()
    for method in ["list_tabs", "spawn", "unregister", "no_such_verb"] {
      try wire.refuses(method, with: -32010)
    }
    try wire.refuses(
      "authenticate", AuthenticateRequest(signature: Data(count: 64)), with: -32010,
      "hello が無い")

    let greeting = try device.greet(on: wire)
    try wire.refuses(
      "authenticate", AuthenticateRequest(signature: greeting.macSignature), with: -32011,
      "Mac の署名を送り返す")
    try wire.refuses(
      "authenticate", AuthenticateRequest(signature: device.sign(greeting.challenge)),
      with: -32010, "乱数は 1 回の authenticate で使い切る")
    try wire.refuses("list_tabs", with: -32010)
  }

  func testADeviceIsRefusedWithoutItsRegistrationOrItsKey() throws {
    let mac = makeMac()
    let device = try mac.register()
    var stranger = RemoteDevice()
    stranger.info = device.info
    let wire = try mac.dial()
    try wire.refuses(
      "hello", HelloRequest(deviceKey: stranger.publicKey, deviceNonce: .remoteNonce()),
      with: -32011)
    try wire.refuses(
      "hello", HelloRequest(deviceKey: device.publicKey, deviceNonce: Data(count: 31)),
      with: -32602, "長さの違う乱数")
    let greeting = try device.greet(on: wire)
    try wire.refuses(
      "authenticate", AuthenticateRequest(signature: stranger.sign(greeting.challenge)),
      with: -32011, "違う鍵の署名")
  }

  func testASignatureMadeForAnotherMachineIsRefused() throws {
    let mac = makeMac()
    let device = try mac.register()
    let wire = try mac.dial()
    let changes: [(String, (inout SessionChallenge) -> Void)] = [
      ("Mac の公開鍵", { $0.macKey = RemoteDevice().publicKey }),
      ("宛先", { $0.hostAddress = Data(count: 16) }),
    ]
    for (label, change) in changes {
      let greeting = try device.greet(on: wire)
      var relayed = greeting.challenge
      change(&relayed)
      XCTAssertFalse(relayed.isValid(greeting.macSignature, by: .mac), label)
      try wire.refuses(
        "authenticate", AuthenticateRequest(signature: device.sign(relayed)), with: -32011,
        "\(label)を替えた登録の情報を読んだデバイスの署名を、別の機械が中継する")
    }
  }

  func testADeviceCallsOnlyTheVerbsOpenToIt() throws {
    let mac = makeMac()
    let wire = try mac.signIn(mac.register())
    let open = Set(ControlServer.deviceVerbNames)
    let closed = Set(ControlServer.verbs.keys).union(ControlServer.handshakeVerbs.keys)
      .subtracting(open)
    XCTAssertTrue(
      closed.isSuperset(of: ["list_agents", "spawn", "send_text", "config_set", "register"]))
    for method in closed.sorted() { try wire.refuses(method, with: -32601, method) }
    for method in ["list_workspaces", "list_tabs", "watch_state"] { try wire.accepts(method) }
    try wire.accepts("read_conversation", ["tabId": mac.target.tabId])
    try wire.accepts("get_request", ["requestId": "r-1"])
    try wire.accepts("answer_request", RemoteRequestAnswer(requestId: "r-1", optionId: "a"))
    let reply = try wire.call("get_tab_text", ["tabId": mac.target.tabId])["result"]
    XCTAssertEqual((reply as? [String: Any])?["text"] as? String, TabTerminalFake.visibleText)
  }

  func testANumberThatJSONCannotWriteIsRefusedOnEveryConnection() throws {
    let mac = makeMac()
    _ = try mac.register()
    let local = ControlWire(target: FakeControlTarget())
    addTeardownBlock { local.teardown() }
    let connections: [(WireClient, helloCode: Int)] = [(try mac.dial(), -32602), (local, -32601)]
    for (wire, helloCode) in connections {
      for (line, code) in [
        (#"{"id":-1e400,"method":"x"}"#, -32600),
        (
          #"{"id":1,"method":"hello","params":{"deviceKey":-1e400,"deviceNonce":""}}"#, helloCode
        ),
      ] {
        wire.sendRaw(Data((line + "\n").utf8))
        let error = wire.nextResponse()?["error"] as? [String: Any]
        XCTAssertEqual(error?["code"] as? Int, code, line)
      }
    }
  }

  func testARefusalNamesTheParameterThatCannotBeRead() throws {
    let mac = makeMac()
    _ = try mac.register()
    let wire = try mac.dial()
    let cases: [([String: Any], String)] = [
      (["deviceKey": "AA=="], "missing deviceNonce"),
      (["deviceKey": "AA==", "deviceNonce": 1], "invalid deviceNonce"),
      (["deviceKey": "?", "deviceNonce": "AA=="], "invalid deviceKey"),
    ]
    for (params, message) in cases {
      let response = wire.request(id: 1, method: "hello", params: params)
      XCTAssertEqual((response?["error"] as? [String: Any])?["message"] as? String, message)
    }
  }

  func testTheControlSocketDoesNotOfferTheVerbsForDevices() {
    let wire = ControlWire(target: FakeControlTarget())
    addTeardownBlock { wire.teardown() }
    for method in [
      "register", "hello", "authenticate", "unregister", "answer_request", "list_start_options",
      "list_start_sources", "start_conversation", "mark_read", "register_push", "send_instruction",
      "cancel_instruction", "get_start", "cancel_start", "dismiss_start",
    ] {
      let error = wire.request(id: 1, method: method)?["error"] as? [String: Any]
      XCTAssertEqual(error?["code"] as? Int, -32601, method)
    }
  }

  func testAConnectionIsCutWhenItDoesNotAuthenticateInTime() throws {
    let mac = makeMac()
    let device = try mac.register()
    let signedIn = try mac.signIn(device)
    let waiting = try mac.dial()
    _ = try device.greet(on: waiting)
    mac.clock.advance(by: 9)
    try waiting.refuses("list_tabs", with: -32010)
    mac.clock.advance(by: 1)
    waiting.waitForDisconnect()
    try signedIn.accepts("list_tabs")
  }

  func testTheAmountBeforeAuthenticationIsLimitedInTotal() throws {
    let mac = makeMac()
    let device = try mac.register()
    let signedIn = try mac.signIn(device)
    let padding = String(repeating: "あ", count: 1000)
    let wire = try mac.dial()
    for _ in 0..<2 { try wire.refuses("list_tabs", ["padding": padding], with: -32010) }
    wire.send(["jsonrpc": "2.0", "id": 1, "method": "list_tabs", "params": ["padding": padding]])
    wire.waitForDisconnect()
    for _ in 0..<4 { try signedIn.refuses("list_tabs", ["padding": padding], with: -32602) }
  }

  func testConnectionsWaitingForAuthenticationAreLimited() throws {
    let mac = makeMac()
    let device = try mac.register()
    let signedIn = try mac.signIn(device)
    let waiting = try (0..<16).map { _ in try mac.dial() }
    for wire in waiting { try wire.refuses("list_tabs", with: -32010) }
    try mac.dial().waitForDisconnect()
    try signedIn.accepts("list_tabs")
    try device.signIn(on: XCTUnwrap(waiting.first))
    try device.signIn(on: mac.dial())
  }

  func testAFifthConnectionOfADeviceReplacesItsOldest() throws {
    let mac = makeMac()
    let device = try mac.register()
    let other = try mac.signIn(mac.register(RemoteDevice(name: "iPad")))
    let wires = try (0..<5).map { _ in try mac.signIn(device) }
    wires[0].waitForDisconnect()
    for wire in wires.dropFirst() { try wire.accepts("list_tabs") }
    try other.accepts("list_tabs")
  }

  func testRemovingADeviceCutsItsConnectionsAtOnce() throws {
    let mac = makeMac()
    let phone = try mac.register()
    let tablet = try mac.register(RemoteDevice(name: "iPad"))
    let (phoneWire, tabletWire) = (try mac.signIn(phone), try mac.signIn(tablet))
    mac.access.remove(phone.publicKey)
    phoneWire.waitForDisconnect()
    try tabletWire.accepts("list_tabs")
    try mac.dial().refuses(
      "hello", HelloRequest(deviceKey: phone.publicKey, deviceNonce: .remoteNonce()),
      with: -32011)
  }

  func testRemovingADeviceCutsItsConnectionsEvenWhenItCannotBeSaved() throws {
    let mac = makeMac()
    _ = try mac.register(RemoteDevice(name: "iPad"))
    let removals: [(String, (RemoteDevice, WireClient) throws -> Void)] = [
      ("Mac で解除", { device, _ in mac.access.remove(device.publicKey) }),
      ("デバイスが解除", { _, wire in try wire.refuses("unregister", with: -32000) }),
    ]
    for (label, remove) in removals {
      let phone = try mac.register()
      let wire = try mac.signIn(phone)
      XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o500), 0)
      try remove(phone, wire)
      XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o700), 0)
      wire.waitForDisconnect()
      XCTAssertEqual(mac.access.devices.map(\.name), ["iPad"], label)
      try mac.dial().refuses(
        "hello", HelloRequest(deviceKey: phone.publicKey, deviceNonce: .remoteNonce()),
        with: -32011, label)
    }
  }

  func testTurningAcceptanceOffCutsConnectionsEvenWhenItCannotBeSaved() throws {
    let mac = makeMac()
    let wire = try mac.signIn(mac.register())
    XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o500), 0)
    mac.access.setEnabled(false)
    XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o700), 0)
    XCTAssertNotNil(mac.access.saveError, "前提: 保存できていない")
    wire.waitForDisconnect()
  }

  func testRequestsThatArriveWithTheRemovalOrTheSwitchOffAreNotRun() throws {
    let requests: () -> [(String, any Encodable)] = {
      [
        ("answer_request", RemoteRequestAnswer(requestId: "r-1", optionId: "a")),
        (
          "cancel_instruction",
          CancelInstructionRequest(tabId: 7, instructionId: UUID(), requestId: UUID())
        ),
        ("mark_read", MarkReadRequest(tabId: 7, stateChangedAt: RemoteTimestamp(RemoteMac.date))),
        ("send_instruction", SendInstructionRequest(tabId: 7, text: "続けて", requestId: UUID())),
        (
          "start_conversation",
          StartConversationRequest(
            workspaceId: FakeControlTarget.workspaceId, agent: "claude", prompt: "直して",
            requestId: UUID())
        ),
        ("list_start_sources", StartSourcesRequest(workspaceId: FakeControlTarget.workspaceId)),
        ("cancel_start", CancelStartRequest(startId: UUID(), requestId: UUID())),
        ("list_tabs", [String: String]()),
      ]
    }
    for (label, first) in [
      ("登録を解除", "unregister"), ("watch_state の処理中にオフ", "watch_state"),
    ] {
      let mac = makeMac()
      mac.target.onRemoteStateBuilt = { mac.access.setEnabled(false) }
      let runs = {
        [
          mac.target.answers.count, mac.target.cancellations.count, mac.target.readMarks.count,
          mac.target.instructions.count, mac.target.startRequests.count,
          mac.target.startSourcesRequests.count, mac.target.cancelledStarts.count,
          mac.target.tabLists.count,
        ]
      }
      let wire = try mac.signIn(mac.register())
      for (method, params) in requests() { try wire.accepts(method, params) }
      XCTAssertEqual(runs(), Array(repeating: 1, count: 8), label)

      var lines = Data()
      for (method, params) in [(first, [String: String]())] + requests() {
        let params = try JSONSerialization.jsonObject(with: JSONEncoder().encode(params))
        lines += try JSONSerialization.data(
          withJSONObject: ["id": 1, "method": method, "params": params])
        lines.append(0x0A)
      }
      wire.sendRaw(lines)
      wire.waitForDisconnect()
      nextTurn()
      XCTAssertEqual(runs(), Array(repeating: 1, count: 8), label)
    }
  }

  func testUnregisteringRemovesOnlyTheDeviceThatAsked() throws {
    let mac = makeMac()
    let phoneWire = try mac.signIn(mac.register())
    let tablet = try mac.register(RemoteDevice(name: "iPad"))
    let tabletWires = try (0..<2).map { _ in try mac.signIn(tablet) }
    try tabletWires[0].accepts("unregister")
    for wire in tabletWires { wire.waitForDisconnect() }
    XCTAssertEqual(mac.access.devices.map(\.name), ["iPhone"])
    try phoneWire.accepts("list_tabs")
  }

  func testTheLastDeviceGetsTheReplyBeforeItsOwnRemovalClosesThePort() throws {
    let mac = makeMac()
    let device = try mac.register()
    let wire = try mac.signIn(device)
    let port = try XCTUnwrap(mac.port)
    try wire.accepts("unregister")
    wire.waitForDisconnect()
    XCTAssertEqual(mac.access.status, .noDevice)
    XCTAssertTrue(TCP.isRefused(port: port))
  }
}
