import Foundation
import OrbeSessionLog
import XCTest

@testable import Orbe

extension ControlWireTests {
  private func event(_ id: String, at seconds: TimeInterval, closed: Bool) throws -> SessionEvent {
    SessionEvent(
      ts: Date(timeIntervalSince1970: 1_800_000_000 + seconds),
      kind: closed ? .closed(origin: .process, reason: nil, title: nil) : .opened,
      workspace: .init(name: "w", rootPath: "/tmp"), cwd: "/tmp",
      agent: try XCTUnwrap(SessionEvent.Agent(command: "claude", sessionId: id)))
  }

  private func events(_ response: [String: Any]?) -> [[String: Any]]? {
    (response?["result"] as? [String: Any])?["events"] as? [[String: Any]]
  }

  func testSessionLogWithoutFileOrWindowIsEmptySuccess() {
    let wire = startWireWithoutTarget()
    let response = wire.request(id: 1, method: "session_log")
    XCTAssertNil(response?["error"], "窓を要さない")
    XCTAssertEqual(events(response)?.count, 0)
    XCTAssertEqual((response?["result"] as? [String: Any])?["truncated"] as? Bool, false)
  }

  func testSessionLogReturnsFileOrderAndHonoursFilters() throws {
    let url = try XCTUnwrap(AgentSessionLog.fileURL)
    for e in [
      try event("a", at: 0, closed: false), try event("b", at: 10, closed: false),
      try event("a", at: 20, closed: true), try event("b", at: 30, closed: true),
    ] {
      try SessionLogWriter.append(e, to: url)
    }
    let wire = startWireWithoutTarget()

    let all = try XCTUnwrap(events(wire.request(id: 1, method: "session_log")))
    XCTAssertEqual(all.count, 4)
    XCTAssertEqual(all[0]["ts"] as? String, "2027-01-15T08:00:00.000Z", "ts は wire の文字列")
    XCTAssertEqual(all[2]["event"] as? String, "closed")
    XCTAssertEqual(all[2]["origin"] as? String, "process")
    XCTAssertNil(all[0]["origin"], "opened に origin は無い")

    let window = wire.request(
      id: 2, method: "session_log",
      params: ["since": "2027-01-15T08:00:10Z", "until": "2027-01-15T08:00:20.000Z"])
    XCTAssertEqual(
      try XCTUnwrap(events(window)).map {
        ($0["agent"] as? [String: Any])?["sessionId"] as? String
      },
      ["b", "a"], "閉区間で絞る（小数秒なしも受理）")

    let only = wire.request(id: 3, method: "session_log", params: ["sessionId": "b"])
    XCTAssertEqual(events(only)?.count, 2)

    let limited = wire.request(id: 4, method: "session_log", params: ["limit": 1])
    XCTAssertEqual(
      (events(limited)?.first?["agent"] as? [String: Any])?["sessionId"] as? String, "b",
      "超過時は新しい側を残す")
    XCTAssertEqual((limited?["result"] as? [String: Any])?["truncated"] as? Bool, true)
  }

  func testSessionLogRejectsMalformedParams() {
    let wire = startWireWithoutTarget()
    var id = 0
    for params in [
      ["since": 12], ["since": "yesterday"], ["until": ["x"]], ["limit": 0],
      ["limit": SessionLogLimits.maxLimit + 1], ["limit": "10"], ["limit": true],
      ["sessionId": 3],
    ] as [[String: Any]] {
      id += 1
      XCTAssertEqual(
        errorCode(wire.request(id: id, method: "session_log", params: params)), -32602,
        "\(params) は -32602")
    }
  }

  func testRestoreSessionsRejectsBadIdLists() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)
    var id = 0
    for ids in [
      [], Array(repeating: "s", count: SessionLogLimits.restoreMaxIds + 1), ["ok", "a;rm -rf /"],
      [""], ["-flag"], ["ok", "--dangerously-skip-permissions"],
    ] {
      id += 1
      XCTAssertEqual(
        errorCode(wire.request(id: id, method: "restore_sessions", params: ["sessionIds": ids])),
        -32602, "\(ids.count) 件 / \(ids.last ?? "") は -32602")
    }
    XCTAssertEqual(
      errorCode(wire.request(id: 99, method: "restore_sessions", params: ["sessionIds": "s-1"])),
      -32602, "配列でない sessionIds は欠落と同じ")
    XCTAssertTrue(fake.restoredSessions.isEmpty, "弾いた要求は target へ届かない")
  }

  func testRestoreSessionsReachesTarget() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)

    let response = wire.request(
      id: 1, method: "restore_sessions", params: ["sessionIds": ["s-1", "s-2"]])
    XCTAssertEqual(fake.restoredSessions.map(\.sessionIds), [["s-1", "s-2"]])
    XCTAssertEqual(
      ((response?["result"] as? [String: Any])?["results"] as? [[String: Any]])?.count, 2)
  }
}
