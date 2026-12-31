import XCTest

@testable import Orbe

struct RecordedTabEvent: Equatable {
  let kind: String
  let tabId: Int
  var value: String?
  var message: String?
  var sessionId: String?
  var failed: Bool?

  static func state(
    _ value: String, _ tabId: Int, message: String? = nil, session: String? = nil,
    failed: Bool? = nil
  ) -> RecordedTabEvent {
    RecordedTabEvent(
      kind: "agent_state", tabId: tabId, value: value, message: message, sessionId: session,
      failed: failed)
  }

  static func title(_ value: String, _ tabId: Int) -> RecordedTabEvent {
    RecordedTabEvent(kind: "title", tabId: tabId, value: value)
  }

  static func pwd(_ value: String, _ tabId: Int) -> RecordedTabEvent {
    RecordedTabEvent(kind: "pwd", tabId: tabId, value: value)
  }

  static func closed(_ tabId: Int) -> RecordedTabEvent {
    RecordedTabEvent(kind: "tab_closed", tabId: tabId)
  }
}

final class TabEventRecorder {
  private let wire: ControlWire
  private var seq = 0

  init(_ wc: WindowController) {
    wire = ControlWire(target: nil)
    ControlServer.shared.connect(wc)
    seq = latestSeq()
  }

  init(_ session: SessionController) {
    wire = ControlWire(target: nil)
    ControlServer.shared.target = session
    seq = latestSeq()
  }

  func teardown() { wire.teardown() }

  func take(file: StaticString = #filePath, line: UInt = #line) -> [RecordedTabEvent] {
    let latest = latestSeq()
    var events: [RecordedTabEvent] = []
    while seq < latest {
      let response = wire.request(
        id: 1, method: "wait_for_event", params: ["after": seq, "timeoutMs": 1000])
      guard let event = (response?["result"] as? [String: Any])?["event"] as? [String: Any],
        let kind = event["kind"] as? String, let tabId = event["tabId"] as? Int,
        let eventSeq = event["seq"] as? Int
      else {
        XCTFail("履歴にあるイベントを読めない: \(response ?? [:])", file: file, line: line)
        return events
      }
      XCTAssertEqual(eventSeq, seq + 1, "イベントの番号が続いていない", file: file, line: line)
      seq = eventSeq
      events.append(
        RecordedTabEvent(
          kind: kind, tabId: tabId, value: event["value"] as? String,
          message: event["message"] as? String, sessionId: event["sessionId"] as? String,
          failed: event["failed"] as? Bool))
    }
    return events
  }

  private func latestSeq() -> Int {
    let response = wire.request(id: 1, method: "list_workspaces")
    return (response?["result"] as? [String: Any])?["seq"] as? Int ?? 0
  }
}
