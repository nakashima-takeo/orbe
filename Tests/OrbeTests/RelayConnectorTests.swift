import CryptoKit
import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeRemoteClient

// すぐに開き、デバイスが来ないままの接続。
private final class OpenRelayChannel: RelayWaiting, @unchecked Sendable {
  let queue = DispatchQueue.main
  var answersPings = true
  private(set) var isCancelled = false

  func wait(_ report: @escaping @MainActor (RelayChannel.Event) -> Void) {
    MainActor.assumeIsolated { report(.opened) }
  }

  func ping(_ answered: @escaping @MainActor () -> Void) {
    if answersPings { MainActor.assumeIsolated { answered() } }
  }

  func cancel() { isCancelled = true }

  func open(for _: any ControlChannelOwner) {}
  func send(_: Data) {}
  func close() {}
}

@MainActor
final class RelayConnectorTests: OrbeTestCase {
  private var relay: StandInRelay!
  private var mac: RemoteMac!

  override func setUpWithError() throws {
    try super.setUpWithError()
    relay = try StandInRelay()
    mac = RemoteMac(offersRelay: true)
    try mac.access.saveRelay(relay.installation)
  }

  override func tearDown() {
    mac?.stop()
    relay?.stop()
    (mac, relay) = (nil, nil)
    super.tearDown()
  }

  private var openings: Int { relay.count(of: "/1/mac") }

  private func awaitStatus(
    _ status: RelayConnector.Status, file: StaticString = #filePath, line: UInt = #line
  ) {
    pumpMain(
      until: { mac.access.status == .relay(status) }, "\(mac.access.status)", file: file,
      line: line)
  }

  private func awaitReady(file: StaticString = #filePath, line: UInt = #line) {
    pumpMain(
      until: { mac.access.entrance?.isReady == true }, "\(mac.access.status)", file: file,
      line: line)
  }

  func testTheStatusTellsWhyTheRelayDoesNotAnswer() throws {
    let refusals: [(StandInRelay.Refusal, RelayConnector.Status)] = [
      (.init(status: 404), .missing), (.init(status: 403, reason: "refused"), .refused),
      (.init(status: 429), .limitReached), (.init(status: 503), .unreachable),
    ]
    _ = try mac.offer(by: .relay)
    for (refusal, status) in refusals {
      relay.refusal = refusal
      mac.network.change()
      awaitStatus(status)
      XCTAssertNil(mac.access.registrationInfo, "つながらない登録の情報を出した")
      relay.refusal = nil
      mac.clock.advance(by: 1)
      awaitStatus(.waiting)
      XCTAssertNotNil(mac.access.registrationInfo)
    }
  }

  func testTheIntervalGrowsAndTheNetworkEndsTheWait() throws {
    relay.refusal = .init(status: 503)
    mac.access.offerRegistration(by: .relay)
    for (count, interval) in [1, 2, 4, 8, 16, 30, 30].enumerated() {
      pumpMain(until: { openings == count + 1 && pendingWait == interval }, "\(pendingWait ?? -1)")
      mac.clock.advance(by: TimeInterval(interval))
    }
    pumpMain(until: { pendingWait == 30 })
    relay.refusal = nil
    mac.network.change()
    awaitStatus(.waiting)
  }

  private var pendingWait: Int? {
    mac.clock.scheduled.map { Int(($0.deadline - mac.clock.timerNow).rounded()) }.min()
  }

  func testARelayThatStopsAnsweringIsLeft() throws {
    let channels = LockedBox<[OpenRelayChannel]>([])
    let mac = RemoteMac(
      offersRelay: true,
      makeRelayChannel: { _, _ in
        let channel = OpenRelayChannel()
        channels.mutate { $0.append(channel) }
        return channel
      })
    defer { mac.stop() }
    try mac.access.saveRelay(relay.installation)
    _ = try mac.offer(by: .relay)
    mac.clock.advance(by: 90)
    XCTAssertEqual(mac.access.status, .relay(.waiting), "応答があるのに切った")
    XCTAssertEqual(channels.get().count, 1)
    channels.get()[0].answersPings = false
    mac.clock.advance(by: 60)
    XCTAssertEqual(mac.access.status, .relay(.connecting), "応答の無い接続を待ち続ける")
    XCTAssertTrue(channels.get()[0].isCancelled)
    mac.clock.advance(by: 1)
    XCTAssertEqual(mac.access.status, .relay(.waiting))
    XCTAssertEqual(channels.get().count, 2)
  }

  func testTheTimeToFinishStartsWithTheFirstBytes() throws {
    let info = try mac.offer(by: .relay)
    mac.clock.advance(by: 20)
    XCTAssertEqual(mac.access.status, .relay(.waiting), "相手がいないまま切れた")
    XCTAssertEqual(openings, 1)

    let device = RelaySocket(to: relay.installation.url, as: .device(info.secret), queue: .main)
    let events = LockedBox<[RelaySocket.Event]>([])
    device.open { event in events.mutate { $0.append(event) } }
    defer { device.close() }
    pumpMain(until: { events.get().count == 1 }, "中継につながらない")
    // 受け取りを待っていないと、相手が閉じたことが伝わらない。
    device.receive { _ in }
    mac.clock.advance(by: 9)
    XCTAssertEqual(mac.access.visitors.count, 0, "何も届いていないのに、相手がいるとみなした")
    device.send(info.secret.registrationId) {}
    pumpMain(until: { mac.access.visitors.count == 1 }, "最初のバイトが届かない")
    mac.clock.advance(by: 9)
    XCTAssertEqual(mac.access.visitors.count, 1)
    mac.clock.advance(by: 1)
    XCTAssertEqual(mac.access.visitors.count, 0, "10 秒で切らない")
    pumpMain(until: { events.get().count == 2 }, "デバイスの側が切れない")
  }

  func testAWaitingConnectionIsOpenedAtMostFiveTimesASecond() throws {
    _ = try mac.offer(by: .relay)
    for count in 2...5 {
      mac.network.change()
      pumpMain(until: { openings == count }, "すぐに開き直さない")
      awaitReady()
    }
    mac.network.change()
    XCTAssertEqual(pendingWait, 1)
    XCTAssertFalse(mac.access.entrance?.isReady == true)
    mac.clock.advance(by: 1)
    awaitReady()
    XCTAssertEqual(openings, 6)
  }

  func testNothingIsLeftOpenWhileTheMacSleeps() throws {
    let phone = Phone()
    defer { phone.hangUp() }
    let registering = phone.register(try mac.offer(by: .relay))
    _ = try registering.awaitCode()
    pumpMain(until: { mac.pending?.candidate != nil }, "番号が届かない")
    mac.access.willSleep()
    XCTAssertNil(mac.access.entrance)
    pumpMain(until: { relay.connectionCount == 0 }, "スリープの前に閉じない")
    let count = openings
    mac.network.change()
    mac.clock.advance(by: 30)
    XCTAssertEqual(openings, count, "スリープの間に開いた")
    XCTAssertNil(mac.access.entrance)
    mac.access.didWake()
    awaitStatus(.waiting)
  }

  func testADeviceThatShowedTheNumberConnectsAgainThroughTheRelay() throws {
    let phone = Phone()
    phone.tailnet.turn(isUp: false)
    defer { phone.hangUp() }
    let registering = phone.register(try mac.offer(by: .relay))
    let code = try registering.awaitCode()
    pumpMain(until: { mac.pending?.candidate != nil }, "番号が届かない")
    mac.clock.advance(by: 1)
    awaitReady()
    mac.pending?.visitor?.end()
    phone.awaitWaits([1])
    phone.clock.advance(by: 1)
    pumpMain(until: { mac.pending?.visitor != nil }, "つなぎ直さない")
    XCTAssertEqual(registering.registration.code, code)
  }

  func testARegistrationWithManyFailuresIsPutAsideAlone() throws {
    let phones = [Phone(), Phone()]
    defer { for phone in phones { phone.hangUp() } }
    for phone in phones {
      mac.clock.advance(by: 1)
      let registering = phone.register(try mac.offer(by: .relay))
      _ = try registering.awaitCode()
      mac.clock.advance(by: 1)
      try phone.approve(registering, on: mac)
      let link = try registering.attempt.value()
      pumpMain(until: { link.status == .connected })
      link.suspend()
    }
    let (failing, other) = (mac.access.devices[0], mac.access.devices[1])
    let wrongKey = PeerPublicKey(P256.KeyAgreement.PrivateKey().publicKey)
    let macId = try XCTUnwrap(mac.access.contents?.macId)
    func connect(_ index: Int, macKey: PeerPublicKey) -> MacLink {
      let link = phones[index].link(
        to: RegisteredMac(
          id: macId, name: "", endpoint: relay.endpoint, macKey: macKey,
          linkSecret: mac.access.devices[index].linkSecret))
      link.resume()
      return link
    }
    let macKey = try XCTUnwrap(mac.access.contents?.macKey).publicKey
    let broken = connect(0, macKey: wrongKey)
    for _ in 0..<3 {
      XCTAssertFalse(mac.access.hasRepeatedFailures(failing))
      mac.clock.advance(by: 1)
      awaitReady()
      pumpMain(until: { phones[0].waits.first == 1 }, "失敗しない: \(phones[0].waits)")
      phones[0].clock.advance(by: 1)
    }
    pumpMain(until: { mac.access.hasRepeatedFailures(failing) }, "失敗を数えない")
    broken.close()
    XCTAssertFalse(mac.access.hasRepeatedFailures(other))
    XCTAssertNil(mac.access.expectedPeers.peer(for: failing.linkSecret.registrationId))

    mac.clock.advance(by: 1)
    awaitReady()
    let blocked = connect(0, macKey: macKey)
    phones[0].awaitWaits([1, 15])
    phones[0].clock.advance(by: 15)
    pumpMain(until: { blocked.status == .unreachable(.notRegistered) }, "\(blocked.status)")
    let working = connect(1, macKey: macKey)
    pumpMain(until: { working.status == .connected }, "ほかの登録まで外れた: \(working.status)")

    mac.clock.advance(by: 30)
    awaitReady()
    XCTAssertTrue(mac.access.hasRepeatedFailures(failing), "つながるまでは、続いている")
    blocked.resume()
    pumpMain(until: { blocked.status == .connected }, "時間がたっても戻らない: \(blocked.status)")
    XCTAssertFalse(mac.access.hasRepeatedFailures(failing))
  }
}
