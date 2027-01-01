import Foundation
import OrbeSessionLog
import os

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
      Log.sessionLog.error(
        """
        load failed: \(Log.errorSummary(error), privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
    }
  }

  func record(_ event: SessionEvent) {
    events.append(event)
    guard let url = Self.fileURL else { return }
    do {
      try SessionLogWriter.append(event, to: url)
    } catch {
      Log.sessionLog.error(
        """
        append failed: \(Log.errorSummary(error), privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
    }
  }

  func lastEvent(sessionId: String) -> SessionEvent? {
    events.last { $0.sessionId == sessionId }
  }
}
