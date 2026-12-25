import Foundation
import OrbeSessionLog

final class AgentSessionLog {
  static var fileURLOverride: URL?

  static var fileURL: URL? {
    fileURLOverride ?? StateDir.base()?.appendingPathComponent("agent-sessions.jsonl")
  }

  private(set) var events: [SessionEvent] = []

  init(now: Date = Date()) {
    guard let url = Self.fileURL else { return }
    do {
      let all = try SessionLogReader.read(url).events
      let kept = SessionLogRetention.prune(all, now: now)
      events = kept
      if kept.count != all.count { try SessionLogWriter.rewrite(kept, to: url) }
    } catch {
      NSLog("%@", "[session-log] load failed: \(error)")
    }
  }

  func record(_ event: SessionEvent) {
    guard AgentSessionId.isSafe(event.sessionId) else { return }
    events.append(event)
    guard let url = Self.fileURL else { return }
    do {
      try SessionLogWriter.append(event, to: url)
    } catch {
      NSLog("%@", "[session-log] append failed: \(error)")
    }
  }

  func lastEvent(sessionId: String) -> SessionEvent? {
    events.last { $0.sessionId == sessionId }
  }
}
