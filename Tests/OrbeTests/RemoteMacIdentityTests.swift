import Darwin
import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeRemoteClient

// 受け取ったバイト列を、本物の Mac との間でそのまま渡す。鍵交換も番号の確認も、正しく通る。
@MainActor
private final class Relay {
  private let listener: RemoteListener
  private let copies = DispatchGroup()
  private let sockets = LockedBox<[Int32]>([])

  init(to mac: RemoteMac) throws {
    let port = try XCTUnwrap(mac.port)
    listener = try RemoteListener.forTest()
    listener.start(from: RemoteMac.loopbackRange) { [copies, sockets] near in
      guard let far = try? TCP.connect(to: "::1", port: port) else {
        close(near)
        return
      }
      var isOn: Int32 = 1
      setsockopt(far, SOL_SOCKET, SO_NOSIGPIPE, &isOn, socklen_t(MemoryLayout<Int32>.size))
      _ = fcntl(near, F_SETFL, 0)
      sockets.mutate { $0 += [near, far] }
      for (source, sink) in [(near, far), (far, near)] {
        DispatchQueue.global().async(group: copies) { Self.copy(from: source, to: sink) }
      }
    }
  }

  var endpoint: RemoteEndpoint {
    .tailscale(host: RemoteMac.loopback.text, port: listener.port)
  }

  func stop() {
    listener.close()
    for socket in sockets.get() { shutdown(socket, SHUT_RDWR) }
    copies.wait()
    for socket in sockets.get() { close(socket) }
  }

  private nonisolated static func copy(from source: Int32, to sink: Int32) {
    var bytes = [UInt8](repeating: 0, count: 1 << 16)
    while true {
      let count = read(source, &bytes, bytes.count)
      guard count > 0, write(sink, bytes, count) == count else { break }
    }
    shutdown(source, SHUT_RDWR)
    shutdown(sink, SHUT_RDWR)
  }
}

@MainActor
final class RemoteMacIdentityTests: OrbeTestCase {
  private struct GreetingWithoutEndpoint: Encodable {
    let macId: UUID
    let macName: String
    let orbeVersion: String
    let verbs: [String]
    let now: RemoteTimestamp

    init(_ greeting: HelloReply) {
      (macId, macName) = (greeting.macId, greeting.macName)
      (orbeVersion, verbs, now) = (greeting.orbeVersion, greeting.verbs, greeting.now)
    }
  }

  private func makePair() -> (RemoteMac, Phone) {
    let (mac, phone) = (RemoteMac(), Phone())
    addTeardownBlock { @MainActor in
      phone.hangUp()
      mac.stop()
    }
    return (mac, phone)
  }

  private func makeRelay(to mac: RemoteMac) throws -> Relay {
    let relay = try Relay(to: mac)
    addTeardownBlock { @MainActor in relay.stop() }
    return relay
  }

  private func awaitStatus(
    _ status: MacLink.Status, of link: MacLink, file: StaticString = #filePath, line: UInt = #line
  ) {
    pumpMain(until: { link.status == status }, "\(link.status)", file: file, line: line)
  }

  // どちらも、つながる相手は本物の Mac で、鍵交換も番号も正しく合う。
  private func replacements(
    of info: RegistrationInfo, relayedTo mac: RemoteMac
  ) throws -> [(String, RegistrationInfo)] {
    var (relayed, renamed) = (info, info)
    relayed.endpoint = try makeRelay(to: mac).endpoint
    renamed.macId = UUID()
    return [("宛先", relayed), ("Mac の ID", renamed)]
  }

  func testAnInfoUnlikeTheMacIsStoppedBeforeTheNumber() throws {
    let (mac, phone) = makePair()
    let info = try mac.offer()
    for (label, replaced) in try replacements(of: info, relayedTo: mac) {
      let stopped = phone.register(replaced)
      XCTAssertEqual(try stopped.attempt.failure(), .infoMismatch, label)
      XCTAssertNil(stopped.registration.code, label)
      XCTAssertNil(phone.reveals, "\(label): 乱数を明かした")
      pumpMain(until: { mac.pending == nil }, "登録の途中の接続が残る")
      XCTAssertEqual(mac.access.registrationInfo, info, label)
      XCTAssertEqual(mac.access.devices.count, 0, label)
    }

    let registering = phone.register(info)
    try phone.approve(registering, on: mac)
    awaitStatus(.connected, of: try registering.attempt.value())
  }

  func testARegisteredDeviceKeepsItsRegistrationWhenTheInfoIsReplaced() throws {
    let (mac, phone) = makePair()
    let link = try phone.connect(to: mac)
    let reveals = phone.reveals
    for (label, replaced) in try replacements(of: mac.offer(), relayedTo: mac) {
      XCTAssertEqual(try phone.register(replaced).attempt.failure(), .infoMismatch, label)
      XCTAssertEqual(phone.reveals, reveals, label)
      XCTAssertEqual(mac.access.devices.map(\.linkSecret), [link.mac.linkSecret], label)
    }
    link.suspend()
    link.resume()
    awaitStatus(.connected, of: link)
  }

  func testAReplacedEndpointIsNotSavedForARegisteredDevice() throws {
    let (mac, phone) = makePair()
    let link = try phone.connect(to: mac)
    let reveals = phone.reveals
    var info = try mac.offer()
    info.endpoint = try makeRelay(to: mac).endpoint
    mac.access.closeRegistration()
    XCTAssertEqual(
      try phone.register(info, known: link.mac).attempt.failure(), .endpointNotChanged)
    XCTAssertEqual(phone.reveals, reveals, "ふつうの登録へ進んだ")
    XCTAssertEqual(mac.access.devices.map(\.linkSecret), [link.mac.linkSecret])
    link.suspend()
    link.resume()
    awaitStatus(.connected, of: link)
  }

  func testASavedMacUnlikeTheMacIsNotUsed() throws {
    let (mac, phone) = makePair()
    let registered = try phone.connect(to: mac)
    registered.suspend()
    pumpMain(until: { mac.connectionCount == 0 }, "接続が残る")
    let known = registered.mac
    for (id, endpoint) in [
      (known.id, try makeRelay(to: mac).endpoint), (UUID(), known.endpoint),
    ] {
      mac.access.update(phone.publicKey) { $0.lastConnectedAt = nil }
      let link = phone.link(
        to: RegisteredMac(
          id: id, name: known.name, endpoint: endpoint, macKey: known.macKey,
          linkSecret: known.linkSecret))
      link.pushDestination = RemoteDevice().pushDestination()
      link.resume()
      phone.awaitWaits([1, 15])
      XCTAssertEqual(link.status, .connecting)
      phone.clock.advance(by: 15)
      awaitStatus(.unreachable(.noResponse), of: link)
      XCTAssertNil(link.state)
      link.close()

      let device = try XCTUnwrap(mac.access.devices.first, "登録が消えた")
      XCTAssertEqual(device.linkSecret, known.linkSecret)
      XCTAssertNotNil(device.lastConnectedAt, "Mac に届いていない")
      XCTAssertNil(device.push)
    }
    registered.resume()
    awaitStatus(.connected, of: registered)
  }

  func testAnAnswerWithoutTheIdOrTheEndpointIsNotUsed() throws {
    let phone = makePair().1
    let mac = try StandInMac()
    addTeardownBlock { @MainActor in mac.stop() }
    let answer = [
      "nonce": Data.remoteNonce().base64EncodedString(), "macId": mac.id.uuidString,
      "endpoint": mac.greeting.endpoint,
    ]
    for missing in ["macId", "endpoint"] {
      mac.answers["register"] = .result(answer.filter { $0.key != missing })
      XCTAssertEqual(
        try phone.register(mac.info()).attempt.failure(), .unreachable(.noResponse), missing)
    }
    XCTAssertEqual(mac.nonces, [])

    mac.answers["hello"] = .result(GreetingWithoutEndpoint(mac.greeting))
    let link = phone.link(to: try mac.registered(macKey: PeerPublicKey(mac.key.publicKey)))
    link.resume()
    phone.awaitWaits([1, 15])
    XCTAssertEqual(link.status, .connecting)
    XCTAssertEqual(mac.requests, ["register", "register", "hello"])
  }

  func testTheMacAnswersWithTheIdAndTheEndpointOfItsInfo() throws {
    let mac = makePair().0
    let info = try mac.offer()
    let endpoint = info.endpoint.text
    var device = RemoteDevice()
    let opening = try mac.begin(device, with: info)
    let registration: RegistrationReply = try opening.wire.nextReply()
    XCTAssertEqual(registration.macId, info.macId)
    XCTAssertEqual(registration.endpoint, endpoint)

    let (nonce, code) = try XCTUnwrap(
      opening.confirmation.reveal(after: registration.nonce, recording: {}))
    try opening.wire.send("confirm", RegistrationNonce(nonce: nonce))
    pumpMain(until: { mac.pending?.candidate?.code == code }, "番号が出ない")
    try mac.approve()
    let approval: HelloReply = try opening.wire.nextReply()
    XCTAssertEqual(approval.endpoint, endpoint)

    (device.info, device.linkSecret) = (info, opening.linkSecret)
    let wire = try mac.dial(device)
    _ = try wire.secure()
    let greeting: HelloReply = try wire.reply(to: "hello")
    XCTAssertEqual(greeting.endpoint, endpoint)
  }
}
