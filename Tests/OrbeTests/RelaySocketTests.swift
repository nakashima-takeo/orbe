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
