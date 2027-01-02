import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

// 続けて届いた要求の 1 つ目の処理中に、残りを実行できなくする。
struct Interruption {
  let label: String
  var verb = "watch_state"
  var prepare: @MainActor (RemoteMac, RemoteDevice) throws -> Void = { _, _ in }
  let interrupt: @MainActor (RemoteMac) -> Void

  @MainActor static let all = [
    Interruption(label: "登録を解除", verb: "unregister", interrupt: { _ in }),
    Interruption(label: "処理中にオフ", interrupt: { $0.access.setEnabled(false) }),
    Interruption(label: "処理中に期限切れ", interrupt: { $0.clock.advance(by: 21) }),
    Interruption(
      label: "処理中に登録し直し",
      prepare: { mac, device in _ = try mac.propose(device, with: mac.offer()) },
      interrupt: { mac in
        if let candidate = mac.pending?.candidate { mac.access.approve(candidate) }
      }),
  ]
}

extension RemoteConnectionTests {
  func testARemovalDuringTheHandshakeLeavesNoConnection() throws {
    let mac = makeMac()
    _ = try mac.register(RemoteDevice(name: "iPad"))
    let stops: [(String, (Data) -> Void)] = [
      ("解除", { mac.access.remove($0) }), ("オフ", { _ in mac.access.setEnabled(false) }),
    ]
    for (label, stop) in stops {
      let device = try mac.register()
      let wire = try mac.dial(device)
      _ = try wire.secure()
      stop(device.publicKey)
      try wire.send("hello", [String: String]())
      wire.waitForDisconnect()
      XCTAssertEqual(mac.connectionCount, 0, label)
    }
  }

  func testRemovingADeviceCutsItsConnectionsAtOnce() throws {
    let mac = makeMac()
    let phone = try mac.register()
    let tablet = try mac.register(RemoteDevice(name: "iPad"))
    let (phoneWire, tabletWire) = (try mac.signIn(phone), try mac.signIn(tablet))
    mac.access.remove(phone.publicKey)
    phoneWire.waitForDisconnect()
    try tabletWire.accepts("list_tabs")
    try mac.dial(phone).waitForDisconnect()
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
      try mac.dial(phone).waitForDisconnect()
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

  private func requests(registering destination: PushDestination) -> [(String, any Encodable)] {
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
      ("list_tabs", [String: String]()), ("register_push", destination),
    ]
  }

  private func runCounts(of target: FakeControlTarget) -> [Int] {
    [
      target.answers.count, target.cancellations.count, target.readMarks.count,
      target.instructions.count, target.startRequests.count, target.startSourcesRequests.count,
      target.cancelledStarts.count, target.tabLists.count,
    ]
  }

  func testRequestsThatCannotBeRunAnyMoreAreNotRun() throws {
    for interruption in Interruption.all {
      let label = interruption.label
      let mac = makeMac()
      mac.target.onRemoteStateBuilt = { interruption.interrupt(mac) }
      let device = try mac.register()
      let wire = try mac.signIn(device)
      for (method, params) in requests(registering: device.pushDestination("a1")) {
        try wire.accepts(method, params)
      }
      XCTAssertEqual(runCounts(of: mac.target), Array(repeating: 1, count: 8), label)
      try interruption.prepare(mac, device)

      var lines = Data()
      let nothing = [String: String]()
      let late = requests(registering: device.pushDestination("b2")) + [("unregister", nothing)]
      for (method, params) in [(interruption.verb, nothing)] + late {
        let params = try JSONSerialization.jsonObject(with: JSONEncoder().encode(params))
        lines += try JSONSerialization.data(
          withJSONObject: ["id": 1, "method": method, "params": params])
        lines.append(0x0A)
      }
      wire.sendRaw(lines)
      wire.waitForDisconnect()
      nextTurn()
      XCTAssertEqual(runCounts(of: mac.target), Array(repeating: 1, count: 8), label)
      XCTAssertEqual(
        mac.access.devices.map { $0.push?.destination?.token },
        interruption.verb == "unregister" ? [] : ["a1"], label)
    }
  }

  func testEveryVerbThatChangesSomethingIsInterrupted() {
    let changing = requests(registering: RemoteDevice().pushDestination()).map(\.0)
    let reading = [
      "get_request", "get_start", "get_tab_text", "list_start_options", "list_workspaces",
      "read_conversation", "watch_state",
    ]
    XCTAssertEqual(
      (changing + ["dismiss_start", "unregister"] + reading).sorted(),
      ControlServer.deviceVerbNames, "解除・オフ・期限切れ・登録し直しと同時に届く場合を確かめていない動詞がある")
  }

  func testUnregisteringRemovesOnlyTheDeviceThatAsked() throws {
    let mac = makeMac()
    let phoneWire = try mac.signIn(mac.register())
    let tablet = try mac.register(RemoteDevice(name: "iPad"))
    let tabletWire = try mac.signIn(tablet)
    try tabletWire.accepts("unregister")
    tabletWire.waitForDisconnect()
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
