import Foundation

public enum SessionLogRetention {
  public static let defaultRetention: TimeInterval = 30 * 86400
  public static let defaultMaxBytes = 5 * 1024 * 1024

  public static func prune(
    _ events: [SessionEvent], now: Date, retention: TimeInterval = defaultRetention,
    maxBytes: Int = defaultMaxBytes
  ) -> [SessionEvent] {
    let cutoff = now.addingTimeInterval(-retention)
    let recent = events.filter { $0.ts >= cutoff }
    var total = 0
    var start = recent.endIndex
    while start > recent.startIndex {
      let size = (try? SessionLogWriter.encodeLine(recent[start - 1]).count) ?? 0
      guard total + size <= maxBytes else { break }
      total += size
      start -= 1
    }
    return Array(recent[start...])
  }
}
