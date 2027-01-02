import CryptoKit
import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class RelaySocketTests: OrbeTestCase {
  private func makeRelay() throws -> StandInRelay {
    let relay = try StandInRelay()
    addTeardownBlock { @MainActor in relay.stop() }
    return relay
  }

  private func open(
    _ url: URL, as role: RelaySocket.Role
  ) -> (socket: RelaySocket, events: LockedBox<[RelaySocket.Event]>) {
    let socket = RelaySocket(to: url, as: role, queue: .main)
    let events = LockedBox<[RelaySocket.Event]>([])
    socket.open { event in events.mutate { $0.append(event) } }
    addTeardownBlock { @MainActor in socket.close() }
    return (socket, events)
  }

  private func ending(
    of events: LockedBox<[RelaySocket.Event]>, file: StaticString = #filePath, line: UInt = #line
  ) -> RelaySocket.Ending? {
    pumpMain(until: { !events.get().isEmpty }, "終わらない", file: file, line: line)
    guard case .ended(let ending) = events.get().first else { return nil }
    return ending
  }

  // 両側が同じ誤った URL で導くと、つながるので気づけない。
  func testBothSidesSendTheValuesForTheURLInTheInfo() throws {
    let relay = try makeRelay()
    let url = relay.installation.url
    let secret = RegistrationSecret()
    _ = open(url, as: .mac(token: relay.installation.token, allowing: [secret]))
    pumpMain(until: { relay.hasWaitingMac }, "待機しない")
    _ = open(url, as: .device(secret))
    pumpMain(until: { relay.headers.count == 2 }, "つながらない")
    let token = secret.relayToken(for: url)
    let hash = Data(SHA256.hash(data: token)).base64URL
    XCTAssertEqual(
      relay.headers[0]["orbe-allow"], secret.registrationId.base64URL + ":" + hash)
    XCTAssertEqual(relay.headers[1]["orbe-token"], token.base64URL)
  }

  func testEachAnswerOfTheRelayIsToldApart() throws {
    let relay = try makeRelay()
    let answers: [(StandInRelay.Refusal, RelaySocket.Ending)] = [
      (.init(status: 403, reason: "refused"), .refused),
      (.init(status: 503, reason: "absent"), .absent), (.init(status: 404), .missing),
      (.init(status: 429), .limitReached), (.init(status: 503), .unreachable),
      (.init(status: 403), .unreachable), (.init(status: 302), .unreachable),
    ]
    for (refusal, expected) in answers {
      relay.refusal = refusal
      let events = open(relay.installation.url, as: .device(RegistrationSecret())).events
      XCTAssertEqual(ending(of: events), expected, "\(refusal)")
    }
    XCTAssertEqual(relay.requests, Array(repeating: "/1/device", count: answers.count))
  }

  func testARelayThatCannotBeReachedIsToldApart() throws {
    let relay = try makeRelay()
    relay.stop()
    let events = open(relay.installation.url, as: .device(RegistrationSecret())).events
    XCTAssertEqual(ending(of: events), .unreachable)
  }

  // 開く途中で取り消すと、開いた接続が残ることがある。残るかは時刻しだいなので、取り消さないことを確かめる。
  func testAConnectionClosedWhileItOpensIsClosedOnceItHasOpened() throws {
    let relay = try makeRelay()
    relay.isSilent = true
    let (socket, events) = open(
      relay.installation.url, as: .mac(token: relay.installation.token, allowing: []))
    pumpMain(until: { relay.connectionCount == 1 }, "つながない")
    socket.close()
    XCTAssertTrue(
      holds(for: 0.1) { relay.connectionCount == 1 }, "0.1 秒の間に、開く途中の接続を取り消した")
    relay.isSilent = false
    XCTAssertTrue(relay.hasWaitingMac, "開き終えていない")
    pumpMain(until: { relay.connectionCount == 0 }, "閉じた接続が残る")
    XCTAssertTrue(events.get().isEmpty, "閉じた後に知らせた")
  }

  func testTheRelayAnswersAPing() throws {
    let relay = try makeRelay()
    let role = RelaySocket.Role.mac(token: relay.installation.token, allowing: [])
    let (socket, events) = open(relay.installation.url, as: role)
    pumpMain(until: { !events.get().isEmpty }, "待機しない")
    let isAnswered = LockedBox(false)
    socket.ping { isAnswered.set(true) }
    pumpMain(until: { isAnswered.get() }, "ping に応答が無い")
  }

  func testLongBytesAreDividedIntoMessagesThatTheRelayAccepts() throws {
    let relay = try makeRelay()
    let secret = RegistrationSecret()
    let role = RelaySocket.Role.mac(token: relay.installation.token, allowing: [secret])
    let (_, macEvents) = open(relay.installation.url, as: role)
    pumpMain(until: { relay.hasWaitingMac && !macEvents.get().isEmpty }, "待機しない")
    let (device, events) = open(relay.installation.url, as: .device(secret))
    pumpMain(until: { !events.get().isEmpty }, "つながらない")

    let bytes = secret.registrationId + Data(repeating: 7, count: 200_000)
    let isSent = LockedBox(false)
    device.send(bytes) { isSent.set(true) }
    pumpMain(until: { relay.messages.reduce(0) { $0 + $1.count } == bytes.count }, "届かない")
    XCTAssertEqual(relay.messages.map(\.count), [65_537, 65_537, 65_537, 200_016 - 196_611])
    XCTAssertEqual(relay.messages.reduce(Data(), +), bytes)
    pumpMain(until: { isSent.get() }, "送り終えたことが伝わらない")
  }
}
