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
    var out: [SessionBurst] = []
    let ordered = closed.enumerated()
      .sorted { ($0.element.ts, $0.offset) < ($1.element.ts, $1.offset) }
      .map(\.element)
    for event in ordered {
      guard let origin = event.closeOrigin else { continue }
      let i = out.count - 1
      if origin != .gesture, i >= 0, out[i].origin == origin,
        let tail = out[i].sessions.last?.ts, event.ts.timeIntervalSince(tail) <= window
      {
        out[i].sessions.append(event)
      } else {
        out.append(SessionBurst(at: event.ts, origin: origin, sessions: [event]))
      }
    }
    return out
  }

  public static func closedGroups(
    events: [SessionEvent], present: Set<String>, window: TimeInterval = burstWindow
  ) -> [SessionBurst] {
    let gone = closedNotPresent(events: events, present: present)
    let keep = Dictionary(gone.map { ($0.sessionId, $0) }, uniquingKeysWith: { _, last in last })
    return bursts(events.filter { $0.closeOrigin != nil }, window: window).compactMap { burst in
      let sessions = burst.sessions.filter { keep[$0.sessionId] == $0 }
      guard !sessions.isEmpty else { return nil }
      return SessionBurst(at: burst.at, origin: burst.origin, sessions: sessions)
    }
  }

  private static func lastEvents(_ events: [SessionEvent]) -> [(index: Int, event: SessionEvent)] {
    var last: [String: (index: Int, event: SessionEvent)] = [:]
    for (index, event) in events.enumerated() { last[event.sessionId] = (index, event) }
    return last.values.sorted { $0.index < $1.index }
  }
}
