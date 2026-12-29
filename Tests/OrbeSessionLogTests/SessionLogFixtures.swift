import Foundation
import OrbeTestSupport
import XCTest

@testable import OrbeSessionLog

enum Fixture {
  static let base = Date(timeIntervalSince1970: 1_800_000_000)

  private static func agent(_ id: String) -> SessionEvent.Agent {
    guard let agent = SessionEvent.Agent(command: "claude", sessionId: id) else {
      preconditionFailure("unsafe fixture sessionId: \(id)")
    }
    return agent
  }

  static func opened(_ id: String, at seconds: TimeInterval, rootPath: String = "/repo")
    -> SessionEvent
  {
    SessionEvent(
      ts: base.addingTimeInterval(seconds), kind: .opened,
      workspace: .init(name: "ws", rootPath: rootPath), cwd: rootPath + "/src",
      agent: agent(id))
  }

  static func closed(
    _ id: String, at seconds: TimeInterval, origin: SessionEvent.CloseOrigin = .process,
    reason: String? = nil, title: String? = nil, rootPath: String = "/repo"
  ) -> SessionEvent {
    SessionEvent(
      ts: base.addingTimeInterval(seconds),
      kind: .closed(origin: origin, reason: reason, title: title),
      workspace: .init(name: "ws", rootPath: rootPath), cwd: rootPath + "/src",
      agent: agent(id))
  }
}

extension XCTestCase {
  func tempLogFile(_ name: String = "agent-sessions.jsonl") throws -> URL {
    let dir = TestScratch.caseDir.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent(name)
  }
}
