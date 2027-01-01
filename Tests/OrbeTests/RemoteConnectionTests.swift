import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class RemoteConnectionTests: OrbeTestCase {
  func makeMac(
    id: Result<UUID, POSIXError> = .success(UUID()), directory: URL = TestScratch.caseDir,
    checkMacKey: @escaping (MacKey) throws -> Void = { try $0.check() }
  ) -> RemoteMac {
    let mac = RemoteMac(id: id, directory: directory, checkMacKey: checkMacKey)
    addTeardownBlock { @MainActor in mac.stop() }
    return mac
  }

  func testARegisteredDeviceReadsTheTabsOnTheSameConnection() throws {
    let mac = makeMac()
    mac.target.tabs = [["tabId": 7, "title": "claude"]]
    let info = try mac.offer()
    let wire = try mac.propose(with: info).wire
    try mac.approve()
    let reply: HelloReply = try wire.nextReply()

    XCTAssertEqual(reply.macId, info.macId)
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

  func testADeviceIsCutWithoutItsRegistrationOrItsKey() throws {
    let mac = makeMac()
    let device = try mac.register()
    let known = try XCTUnwrap(device.linkSecret)
    var stranger = RemoteDevice()
    stranger.info = device.info
    try mac.connect(stranger, by: known).waitForDisconnect()
    try mac.connect(device, by: XCTUnwrap(RegistrationSecret(.remoteNonce(), for: .link)))
      .waitForDisconnect()
    try mac.connect(device, by: known, macKey: PeerPublicKey(stranger.key.publicKey))
      .waitForDisconnect()
    try mac.signIn(device).accepts("list_tabs")
  }

  func testNothingButTheGreetingIsAcceptedBeforeIt() throws {
    let mac = makeMac()
    let device = try mac.register()
    for method in ["list_tabs", "spawn", "unregister", "register", "confirm", "no_such_verb"] {
      let wire = try mac.dial(device)
      _ = try wire.secure()
      try wire.send(method, [String: String]())
      wire.waitForDisconnect()
    }
    XCTAssertEqual(mac.target.tabLists.count, 0)
    XCTAssertEqual(mac.access.devices.count, 1)
  }

  func testADeviceCallsOnlyTheVerbsOpenToIt() throws {
    let mac = makeMac()
    let wire = try mac.signIn(mac.register())
    let open = Set(ControlServer.deviceVerbNames)
    let closed = Set(ControlServer.verbs.keys).union(["register", "confirm", "hello"])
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
    let remote = try mac.signIn(mac.register())
    let local = ControlWire(target: FakeControlTarget())
    addTeardownBlock { local.teardown() }
    for (wire, markCode) in [(remote, -32602), (local, -32601)] as [(WireClient, Int)] {
      for (line, code) in [
        (#"{"id":-1e400,"method":"x"}"#, -32600),
        (
          #"{"id":1,"method":"mark_read","params":{"tabId":-1e400,"stateChangedAt":""}}"#, markCode
        ),
      ] {
        wire.sendRaw(Data((line + "\n").utf8))
        wire.isRefused(with: code, line)
      }
    }
  }

  func testARefusalNamesTheParameterThatCannotBeRead() throws {
    let mac = makeMac()
    let wire = try mac.signIn(mac.register())
    let cases: [(Any?, String)] = [
      (nil, "missing encryptionKey"), (1, "invalid encryptionKey"), ("?", "invalid encryptionKey"),
    ]
    for (key, message) in cases {
      var params: [String: Any] = ["token": "a1", "environment": "development"]
      params["encryptionKey"] = key
      let response = wire.request(id: 1, method: "register_push", params: params)
      XCTAssertEqual((response?["error"] as? [String: Any])?["message"] as? String, message)
    }
  }

  func testTheControlSocketDoesNotOfferTheVerbsForDevices() {
    let wire = ControlWire(target: FakeControlTarget())
    addTeardownBlock { wire.teardown() }
    for method in [
      "register", "confirm", "hello", "unregister", "answer_request", "list_start_options",
      "list_start_sources", "start_conversation", "mark_read", "register_push", "send_instruction",
      "cancel_instruction", "get_start", "cancel_start", "dismiss_start",
    ] {
      let error = wire.request(id: 1, method: method)?["error"] as? [String: Any]
      XCTAssertEqual(error?["code"] as? Int, -32601, method)
    }
  }

  func testAConnectionIsCutWhenItDoesNotGreetInTime() throws {
    let mac = makeMac()
    let device = try mac.register()
    let signedIn = try mac.signIn(device)
    try mac.pass(10, keeping: signedIn)
    try signedIn.accepts("list_tabs")

    let offer = try mac.offer()
    let silent = try mac.connect()
    let unconfirmed = try mac.begin(RemoteDevice(name: "iPad"), with: offer).wire
    pumpMain(until: { mac.pending != nil && mac.access.visitors.count == 2 }, "受け付けない")
    // 確認を返しておかないと、受け取りの確認の 10 秒でも切れ、どちらの打ち切りか分からない。
    let _: RegistrationReply = try unconfirmed.nextReply()
    try unconfirmed.exchange(until: { mac.pending?.visitor?.channel.isDelivered == true })
    mac.clock.advance(by: 9)
    XCTAssertEqual(mac.access.visitors.count, 2)
    mac.clock.advance(by: 1)
    for wire in [silent, unconfirmed] { wire.waitForDisconnect() }
    pumpMain(until: { mac.pending == nil }, "枠が空かない")
    XCTAssertNotNil(mac.access.validOffer, "番号を出していなければ、登録の情報は有効のまま")
  }

  func testTheAmountBeforeTheGreetingIsLimited() throws {
    let mac = makeMac()
    let device = try mac.register()
    let wire = try mac.dial(device)
    _ = try wire.secure()
    wire.sendRaw(Data(repeating: 0x20, count: RemoteChannel.longestVisit))
    wire.waitForDisconnect()
    let signedIn = try mac.signIn(device)
    let padding = String(repeating: "あ", count: RemoteChannel.longestVisit)
    try signedIn.refuses("list_tabs", ["padding": padding], with: -32602)
  }

  func testConnectionsWaitingForTheGreetingAreLimited() throws {
    let mac = makeMac()
    let device = try mac.register()
    let signedIn = try mac.signIn(device)
    let waiting = try (0..<16).map { _ in try mac.connect() }
    pumpMain(until: { mac.access.visitors.count == 16 }, "受け付けない")
    try mac.connect().waitForDisconnect()
    try signedIn.accepts("list_tabs")
    waiting[0].teardown()
    pumpMain(until: { mac.access.visitors.count == 15 }, "枠が空かない")
    _ = try mac.signIn(device)
  }

  func testANewConnectionOfADeviceReplacesTheOldOneBeforeItsHeldRequestRuns() throws {
    let mac = makeMac()
    let device = try mac.register()
    let other = try mac.signIn(mac.register(RemoteDevice(name: "iPad")))
    let old = try mac.signIn(device)
    let held = try old.sealed(
      "send_instruction", SendInstructionRequest(tabId: 7, text: "続けて", requestId: UUID()))
    let new = try mac.signIn(device)
    old.transmit(held)
    old.waitForDisconnect()
    try new.accepts(
      "send_instruction", SendInstructionRequest(tabId: 7, text: "やめて", requestId: UUID()))
    XCTAssertEqual(mac.target.instructions.map(\.text), ["やめて"])
    try other.accepts("list_tabs")
  }

  func testChangesAreGatheredUntilTheDeviceHasReceivedTheLastOne() throws {
    let mac = makeMac()
    let wire = try mac.signIn(mac.register())
    try wire.accepts("watch_state")
    let id = UUID()
    func rename(to name: String) {
      let count = mac.target.remoteStateCount
      mac.publish(
        RemoteState(
          workspaces: [.init(id: id, name: name, rootPath: "/tmp", order: 0)], tabs: [],
          requests: []))
      pumpMain(until: { mac.target.remoteStateCount > count }, "状態を読み取らない")
      mac.server.queue.sync {}
    }
    func nextNames() throws -> [String] {
      let message = try XCTUnwrap(wire.nextResponse())
      XCTAssertEqual(message["method"] as? String, "state_changed")
      let change = try JSONDecoder().decode(
        RemoteStateChange.self,
        from: JSONSerialization.data(withJSONObject: XCTUnwrap(message["params"])))
      return change.workspaces.changed.map(\.name)
    }
    try mac.settle(wire)
    wire.holdsReceipts = true
    rename(to: "a")
    XCTAssertEqual(try nextNames(), ["a"])
    rename(to: "b")
    rename(to: "c")
    wire.holdsReceipts = false
    XCTAssertEqual(try nextNames(), ["c"])
    try wire.accepts("list_tabs")
  }
}
