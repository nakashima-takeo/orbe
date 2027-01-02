import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

struct HarnessPromptLog {
  private let path: String

  init(name: String = "prompts.jsonl") {
    path = TestScratch.caseDir.appendingPathComponent(name).path
  }

  var launchArguments: [String] { ["--dump-prompts", path] }

  var texts: [String] { values("text") }
  var models: [String] { values("model") }

  private func values(_ key: String) -> [String] {
    let data = FileManager.default.contents(atPath: path) ?? Data()
    return data.split(separator: 0x0A).compactMap {
      HarnessJSONValue.parse(line: Data($0))?[key]?.stringValue
    }
  }
}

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
