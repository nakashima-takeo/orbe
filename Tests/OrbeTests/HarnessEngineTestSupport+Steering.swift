import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessEngineTestSupport {
  static func startSteerableTurn(
    _ text: String, in hub: HarnessHub, file: StaticString = #filePath, line: UInt = #line
  ) {
    hub.submitHuman(text)
    pumpMain(
      until: { hub.acceptsSteering }, timeout: timeout, "ターンが割り込みを受け付ける",
      file: file, line: line)
  }

  static func sendNow(
    _ shown: String, in hub: HarnessHub, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let input = try XCTUnwrap(
      hub.queuedHumanInputs.first { $0.shown == shown }, "予約に無い: \(shown)", file: file, line: line)
    hub.sendNow(input.id)
  }

  static func queueAndSendNow(
    _ text: String, in hub: HarnessHub, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    hub.submitHuman(text)
    try sendNow(text, in: hub, file: file, line: line)
  }
}
