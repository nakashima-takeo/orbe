import Foundation

public struct SessionBurst: Equatable {
  public var at: Date
  public var origin: SessionEvent.CloseOrigin
  public var sessions: [SessionEvent]

  public init(at: Date, origin: SessionEvent.CloseOrigin, sessions: [SessionEvent]) {
    self.at = at
    self.origin = origin
    self.sessions = sessions
  }

  public var atISO: String { SessionEvent.iso8601(at) }
}

public enum SessionLogQuery {
  public static let burstWindow: TimeInterval = 5

  public static func closedNotPresent(events: [SessionEvent], present: Set<String>)
    -> [SessionEvent]
  {
    lastEvents(events).compactMap { entry in
      guard entry.event.closeOrigin != nil, !present.contains(entry.event.sessionId) else {
        return nil
      }
      return entry.event
    }
  }

  public static func bursts(_ closed: [SessionEvent], window: TimeInterval = burstWindow)
    -> [SessionBurst]
  {
    indexedBursts(closed, window: window).map(\.burst)
  }

  public static func closedGroups(
    events: [SessionEvent], present: Set<String>, window: TimeInterval = burstWindow
  ) -> [SessionBurst] {
    // 同じ `closed` の行が 2 つ並ぶことがあるので、値ではなく位置で見分ける。
    let last = Set(lastEvents(events).map(\.index))
    return indexedBursts(events, window: window).compactMap { burst, indices in
      let sessions = zip(indices, burst.sessions)
        .filter { index, event in last.contains(index) && !present.contains(event.sessionId) }
        .map(\.1)
      guard !sessions.isEmpty else { return nil }
      return SessionBurst(at: burst.at, origin: burst.origin, sessions: sessions)
    }
  }

  private static func indexedBursts(_ events: [SessionEvent], window: TimeInterval)
    -> [(burst: SessionBurst, indices: [Int])]
  {
    var out: [(burst: SessionBurst, indices: [Int])] = []
    let ordered = events.enumerated()
      .sorted { ($0.element.ts, $0.offset) < ($1.element.ts, $1.offset) }
    for (index, event) in ordered {
      guard let origin = event.closeOrigin else { continue }
      let i = out.count - 1
      if origin != .gesture, i >= 0, out[i].burst.origin == origin,
        let tail = out[i].burst.sessions.last?.ts, event.ts.timeIntervalSince(tail) <= window
      {
        out[i].burst.sessions.append(event)
        out[i].indices.append(index)
      } else {
        out.append((SessionBurst(at: event.ts, origin: origin, sessions: [event]), [index]))
      }
    }
    return out
  }

  private static func lastEvents(_ events: [SessionEvent]) -> [(index: Int, event: SessionEvent)] {
    var last: [String: (index: Int, event: SessionEvent)] = [:]
    for (index, event) in events.enumerated() { last[event.sessionId] = (index, event) }
    return last.values.sorted { $0.index < $1.index }
  }
}
