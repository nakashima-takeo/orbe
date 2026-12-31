import Foundation

struct HarnessRewindPoint: Equatable, Sendable {
  let entryIndex: Int
  let text: String

  static func all(in entries: [HarnessEntry]) -> [HarnessRewindPoint] {
    entries.enumerated().compactMap { index, entry in
      guard case .delivered(let items) = entry else { return nil }
      let utterances = items.filter(\.kind.isUserUtterance)
      guard !utterances.isEmpty else { return nil }
      return HarnessRewindPoint(
        entryIndex: index, text: utterances.map(\.shown).joined(separator: "\n"))
    }
  }
}

extension HarnessEntry {
  var isRewindPoint: Bool {
    if case .delivered(let items) = self {
      items.contains(where: \.kind.isUserUtterance)
    } else {
      false
    }
  }
}

struct HarnessRewindSettings: Equatable, Sendable {
  let kind: HarnessAgentKind
  let model: String?
  let effort: String?

  init(rewinding entries: [HarnessEntry], to index: Int, currentKind: HarnessAgentKind) {
    let firstRemovedHandoff = entries[index...].lazy.compactMap { entry -> HarnessAgentKind? in
      if case .parentHandoff(let handoff) = entry { handoff.fromKind } else { nil }
    }.first
    self.init(
      rewinding: entries, to: index,
      kind: entries[..<index].lastUsedKind ?? firstRemovedHandoff ?? currentKind)
  }

  init(rewinding entries: [HarnessEntry], to index: Int, kind: HarnessAgentKind) {
    let kept = entries[..<index]
    let model = kept.lastUsedModel
    self.kind = kind
    self.model = model
    let nearestFirst = Array(kept.reversed()) + entries[index...]
    effort =
      nearestFirst.lazy.compactMap { entry -> HarnessTurnMeta? in
        guard case .outcome(.completed(_, _, _, let meta?)) = entry, meta.kind == kind,
          meta.model == model
        else { return nil }
        return meta
      }.first?.effort
  }
}

struct HarnessRewindPlan: Equatable, Sendable {
  struct Session: Equatable, Sendable {
    let id: String
    let keptCount: Int
    let entries: [HarnessEntry]
    let settings: HarnessRewindSettings
    let context: HarnessContextEnd
  }

  let root: Session
  let children: [Session]
  let removedSessionIds: Set<String>
  let histories: [HarnessSessionHistory]

  var opening: HarnessSessionOpening {
    if case .position(let position) = root.context { .fork(position) } else { .new }
  }

  init?(to index: Int, in histories: [HarnessSessionHistory]) {
    guard let root = histories.first else { return nil }
    var truncation = HarnessRewindTruncation(histories: histories)
    let settings = HarnessRewindSettings(
      rewinding: root.entries, to: index, currentKind: root.kind)
    guard truncation.truncate(root, at: index, settings: settings),
      let truncatedRoot = truncation.sessions[root.id]
    else { return nil }
    self.root = truncatedRoot
    let removed = truncation.removedSessionIds
    removedSessionIds = removed
    children = histories.dropFirst().compactMap { history in
      removed.contains(history.id) ? nil : truncation.sessions[history.id]
    }
    self.histories = histories.compactMap { history in
      guard !removed.contains(history.id) else { return nil }
      guard let session = truncation.sessions[history.id] else { return history }
      var truncated = history
      truncated.kind = session.settings.kind
      truncated.model = session.settings.model
      truncated.entries = session.entries
      truncated.inbox = []
      return truncated
    }
  }

  static func visibleCount(of entries: ArraySlice<HarnessEntry>) -> Int {
    var visible = entries.endIndex
    for index in entries.indices.reversed() {
      switch entries[index] {
      case .parentHandoff:
        visible = index
      case .released, .contextPosition, .rewound:
        continue
      case .connected(let info) where !info.resumed:
        continue
      case .model(let entry) where entry.result == .fallback:
        continue
      case .approvalPolicy(let entry) where entry.result == .fallback:
        continue
      default:
        return visible
      }
    }
    return visible
  }
}

extension BidirectionalCollection where Element == HarnessEntry {
  fileprivate var lastUsedKind: HarnessAgentKind? {
    for entry in reversed() {
      switch entry {
      case .contextPosition(let position), .rewound(let position): return position.kind
      case .parentHandoff(let handoff): return handoff.toKind
      case .outcome(.completed(_, _, _, let meta?)): if let kind = meta.kind { return kind }
      default: continue
      }
    }
    return nil
  }

  fileprivate var lastUsedModel: String? {
    for entry in reversed() {
      switch entry {
      case .outcome(.completed(_, _, _, let meta?)): if meta.kind != nil { return meta.model }
      case .parentHandoff(let handoff): return handoff.toModel
      case .connected(let info): return info.model
      case .model(let entry) where entry.result == .switched || entry.result == .fallback:
        return entry.current
      default: continue
      }
    }
    return nil
  }
}
