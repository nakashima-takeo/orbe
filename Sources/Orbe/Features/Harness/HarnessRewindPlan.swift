import Foundation

struct HarnessRewindPoint: Equatable, Sendable {
  let entryIndex: Int
  let text: String

  static func all(in entries: [HarnessEntry]) -> [HarnessRewindPoint] {
    entries.enumerated().compactMap { index, entry in
      guard case .delivered(let items, _) = entry else { return nil }
      let utterances = items.filter(\.kind.isUserInput)
      guard !utterances.isEmpty else { return nil }
      return HarnessRewindPoint(
        entryIndex: index, text: utterances.map(\.shown).joined(separator: "\n"))
    }
  }
}

extension HarnessEntry {
  var isRewindPoint: Bool {
    if case .delivered(let items, _) = self {
      items.contains(where: \.kind.isUserInput)
    } else {
      false
    }
  }
}

struct HarnessRewindSource: Equatable, Sendable {
  let histories: [HarnessSessionHistory]
  var effortPolicy = HarnessEffortPolicy()
}

struct HarnessRewindSettings: Equatable, Sendable {
  let kind: HarnessAgentKind
  let model: String?
  let effort: HarnessEffortRecord?

  init(
    rewinding history: HarnessSessionHistory, to index: Int, effortPolicy: HarnessEffortPolicy
  ) {
    let entries = history.entries
    let firstRemovedHandoff = entries[index...].lazy.compactMap { entry -> HarnessAgentKind? in
      if case .parentHandoff(let handoff) = entry { handoff.fromKind } else { nil }
    }.first
    self.init(
      rewinding: history, to: index,
      kind: entries[..<index].lastUsedKind ?? firstRemovedHandoff ?? history.kind,
      effortPolicy: effortPolicy)
  }

  init(
    rewinding history: HarnessSessionHistory, to index: Int, kind: HarnessAgentKind,
    effortPolicy: HarnessEffortPolicy
  ) {
    let model = history.entries[..<index].lastUsedModel
    self.kind = kind
    self.model = model
    if case .delivered(_, let record?) = history.entries[index] {
      effort = record
    } else if let turn = history.completedTurn(nearestTo: index, kind: kind, model: model) {
      effort = turn.effort.map(HarnessEffortRecord.desired)
    } else if history.kind == kind, history.model == model {
      effort = history.desiredEffort.map(HarnessEffortRecord.desired)
    } else {
      effort = model.flatMap { effortPolicy.defaults[kind]?[$0] }.map(HarnessEffortRecord.desired)
    }
  }
}

extension HarnessSessionHistory {
  fileprivate func completedTurn(
    nearestTo index: Int, kind: HarnessAgentKind, model: String?
  ) -> HarnessTurnMeta? {
    let nearestFirst = Array(entries[..<index].reversed()) + entries[index...]
    return nearestFirst.lazy.compactMap { entry -> HarnessTurnMeta? in
      guard case .outcome(.completed(_, _, _, let meta?)) = entry, meta.kind == kind,
        meta.model == model
      else { return nil }
      return meta
    }.first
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

  init?(to index: Int, in source: HarnessRewindSource) {
    let histories = source.histories
    guard let root = histories.first else { return nil }
    var truncation = HarnessRewindTruncation(source: source)
    let settings = HarnessRewindSettings(
      rewinding: root, to: index, effortPolicy: source.effortPolicy)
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
