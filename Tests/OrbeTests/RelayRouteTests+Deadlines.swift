import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeRemoteClient

extension RelayRouteTests {
  private func connect(
    _ phone: Phone, to mac: RemoteMac, through relay: StandInRelay
  ) throws -> MacLink {
    try mac.access.saveRelay(relay.installation)
    let link = try register(phone, on: mac, by: .relay)
    awaitWaiting(mac)
    return link
  }

  private func instructAndAnswer(
    _ link: MacLink, in tab: Int
  ) -> [Attempt<Void, RequestFailure>] {
    let deadline = link.makeDeadline()
    return [
      Attempt { () async throws(RequestFailure) in
        _ = try await link.instruct(
          SendInstructionRequest(tabId: tab, text: "続けて", requestId: UUID()), by: deadline)
      },
      Attempt { () async throws(RequestFailure) in
        _ = try await link.answer(
          RemoteRequestAnswer(requestId: "r-1", optionId: "a"), by: deadline)
      },
    ]
  }

  private func assertFails(
    _ attempts: [Attempt<Void, RequestFailure>], wasSent: Bool, file: StaticString = #filePath,
    line: UInt = #line
  ) throws {
    for attempt in attempts {
      guard case .unreachable(_, wasSent: wasSent) = try attempt.failure(file: file, line: line)
      else {
        XCTFail("送ったかどうかが違う", file: file, line: line)
        continue
      }
    }
  }

  func testTheMacDoesNotRunWhatTheRelayHeldPastTheLimit() throws {
    for (seconds, runs) in [(10.0, true), (21.0, false)] {
      let relay = try makeRelay()
      let (mac, phone) = (makeMac(), makePhone())
      let link = try connect(phone, to: mac, through: relay)
      pumpMain(
        until: {
          mac.clock.scheduled.contains { ($0.deadline - mac.clock.timerNow).rounded() == 5 }
        }, "確認が返らない")

      relay.isHolding = true
      let sending = instructAndAnswer(link, in: mac.target.tabId)
      pumpMain(until: { relay.heldCount > 0 }, "中継に届かない")
      mac.clock.advance(by: seconds)
      XCTAssertEqual(mac.target.instructions.count + mac.target.answers.count, 0)
      relay.release()

      if runs {
        for attempt in sending { try attempt.value() }
      } else {
        phone.awaitWaits([1, 15, 15, 15])
        phone.clock.advance(by: 15)
        try assertFails(sending, wasSent: true)
        awaitStatus(.connected, of: link)
      }
      XCTAssertEqual(mac.target.instructions.count, runs ? 1 : 0, "\(seconds) 秒")
      XCTAssertEqual(mac.target.answers.count, runs ? 1 : 0, "\(seconds) 秒")
    }
  }

  func testARequestThatWaitedForTheRelayIsNotSentPastItsLimit() throws {
    let relay = try makeRelay()
    let (mac, phone) = (makeMac(), makePhone())
    let link = try connect(phone, to: mac, through: relay)
    relay.refusal = .init(status: 503)
    mac.server.disconnect(deviceKey: phone.publicKey)
    phone.awaitWaits([1, 15])
    let sending = instructAndAnswer(link, in: mac.target.tabId)
    phone.awaitWaits([1, 15, 15, 15])
    phone.clock.advance(by: 15)
    try assertFails(sending, wasSent: false)

    relay.refusal = nil
    pumpMain(
      until: {
        link.resume()
        return link.status == .connected
      }, "\(link.status)")
    XCTAssertEqual(mac.target.instructions.count, 0)
    XCTAssertEqual(mac.target.answers.count, 0)
  }
}
