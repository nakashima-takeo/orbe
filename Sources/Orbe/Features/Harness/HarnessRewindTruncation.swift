import Foundation

struct HarnessRewindTruncation {
  let histories: [HarnessSessionHistory]
  private(set) var sessions: [String: HarnessRewindPlan.Session] = [:]
  private(set) var removedSessionIds: Set<String> = []
  private var requestedIndices: [String: Int] = [:]

  init(histories: [HarnessSessionHistory]) {
    self.histories = histories
  }

  mutating func truncate(
    _ history: HarnessSessionHistory, at index: Int, settings: HarnessRewindSettings
  ) -> Bool {
    let isRoot = history.parentId == nil
    let kept = history.entries[..<index]
    let context = kept.contextEnd
    switch context {
    case .position: break
    case .empty: guard isRoot else { return false }
    case .unknown: return false
    }
    let removed = history.entries[index...]
    for entry in removed {
      if case .agentStarted(let started) = entry { removeSubtree(of: started.child) }
    }
    for (childId, resumption) in Self.firstResumptions(in: removed) {
      guard truncateChild(childId, resumedBy: resumption) else { return false }
    }
    guard let undelivered = undeliveredItems(of: history, from: index) else { return false }

    var entries = Array(kept)
    if undelivered != entries.lastUndelivered { entries.append(.undelivered(items: undelivered)) }
    let unansweredWaits = Array(kept).waitsAtLastBoundary.filter { wait in
      !undelivered.contains { HarnessMessages.isAnswer($0.kind, summary: $0.summary, to: wait) }
    }
    if !unansweredWaits.isEmpty {
      entries.append(.cancelled(cause: .interrupt, waits: unansweredWaits))
    }
    if !isRoot, case .position(let position) = context { entries.append(.rewound(position)) }
    sessions[history.id] = HarnessRewindPlan.Session(
      id: history.id, keptCount: index, entries: entries, settings: settings, context: context)
    return true
  }

  private struct Resumption {
    let childKind: HarnessAgentKind
    let childEntryCount: Int?
  }

  private static func firstResumptions(
    in entries: ArraySlice<HarnessEntry>
  ) -> [String: Resumption] {
    var resumptions: [String: Resumption] = [:]
    for entry in entries {
      guard case .agentResumed(let child, let childKind, _, let count) = entry,
        resumptions[child] == nil
      else { continue }
      resumptions[child] = Resumption(childKind: childKind, childEntryCount: count)
    }
    return resumptions
  }

  private mutating func removeSubtree(of sessionId: String) {
    guard removedSessionIds.insert(sessionId).inserted else { return }
    for history in histories where history.parentId == sessionId {
      removeSubtree(of: history.id)
    }
  }

  private mutating func truncateChild(_ childId: String, resumedBy resumption: Resumption) -> Bool {
    guard !removedSessionIds.contains(childId),
      let child = histories.first(where: { $0.id == childId })
    else { return true }
    guard let count = resumption.childEntryCount, count <= child.entries.count else {
      return false
    }
    let delivered = child.entries[count...].firstIndex { $0.deliversParentRequest }
    let failed = child.entries.indices[count...].first {
      child.entries[$0].isFailure && !child.entries[..<$0].endsInsideTurn
    }
    requestedIndices[childId] = [delivered, failed].compactMap { $0 }.min()
    guard let delivered else { return true }
    let settings = HarnessRewindSettings(
      rewinding: child, to: delivered, kind: resumption.childKind)
    return truncate(child, at: delivered, settings: settings)
  }

  private func undeliveredItems(
    of history: HarnessSessionHistory, from index: Int
  ) -> [HarnessDelivery]? {
    guard case .delivered(let selected, _) = history.entries[index] else { return nil }
    let kept = Array(history.entries[..<index])
    let unseen = kept.entriesSinceContextEnd.deliveredItems
    let later =
      history.entries[(index + 1)...].deliveredItems
      + history.inbox.map(HarnessDeliveredItem.init(from:))
    let moved: [HarnessDelivery?] =
      unseen.restoredDeliveries + kept.lastUndelivered + selected.restoredDeliveries
      + later.filter { isOriginKept(of: $0, by: kept) }.restoredDeliveries
    guard moved.allSatisfy({ $0 != nil }) else { return nil }
    return moved.compactMap { $0 }.reduce(into: []) { deliveries, delivery in
      if !deliveries.contains(delivery) { deliveries.append(delivery) }
    }
  }

  private func isOriginKept(of item: HarnessDeliveredItem, by kept: [HarnessEntry]) -> Bool {
    switch item.kind {
    case .childDone, .childFailed, .childQuestion:
      guard let childId = HarnessMessages.extractLeadingSessionId(from: item.summary),
        !removedSessionIds.contains(childId)
      else { return false }
      guard let requested = requestedIndices[childId], let count = item.childEntryCount else {
        return true
      }
      return count <= requested
    case .userAnswer:
      return kept.contains { entry in
        guard case .userAnswered(let question, _) = entry else { return false }
        return HarnessMessages.isAnswer(item.kind, summary: item.summary, to: .user(question))
      }
    case .human, .skill, .fromParent, .notice:
      return false
    }
  }
}

extension HarnessDelivery {
  fileprivate init?(restoring item: HarnessDeliveredItem) {
    guard let text = item.text else { return nil }
    self.init(
      kind: item.kind, summary: item.summary, shown: item.shown, text: text,
      childEntryCount: item.childEntryCount)
  }
}

extension [HarnessDeliveredItem] {
  fileprivate var restoredDeliveries: [HarnessDelivery?] {
    filter(\.kind.isRedeliverable).map(HarnessDelivery.init(restoring:))
  }
}

extension HarnessEntry {
  fileprivate var deliversParentRequest: Bool {
    guard case .delivered(let items, _) = self else { return false }
    return items.contains { $0.kind == .fromParent }
  }

  fileprivate var isFailure: Bool {
    if case .outcome(.failed) = self { true } else { false }
  }
}

extension Sequence<HarnessEntry> {
  fileprivate var deliveredItems: [HarnessDeliveredItem] {
    flatMap { entry -> [HarnessDeliveredItem] in
      if case .delivered(let items, _) = entry { items } else { [] }
    }
  }
}

extension [HarnessEntry] {
  fileprivate var waitsAtLastBoundary: [HarnessWait] {
    switch lastBoundary {
    case .outcome(.completed(let waits, _, _, _)), .outcome(.failed(_, let waits, _)): waits
    case .outcome(.cancelled), .cancelled, nil: []
    }
  }
}
