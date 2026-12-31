import Foundation

struct HarnessRewindTruncation {
  let source: HarnessRewindSource
  private(set) var sessions: [String: HarnessRewindPlan.Session] = [:]
  private(set) var removedSessionIds: Set<String> = []

  private var histories: [HarnessSessionHistory] { source.histories }

  init(source: HarnessRewindSource) {
    self.source = source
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
    let resumptions = Self.firstResumptions(in: removed)
    for (childId, resumption) in resumptions {
      guard truncateChild(childId, resumedBy: resumption) else { return false }
    }
    guard let undelivered = undeliveredItems(of: history, from: index, resumptions: resumptions)
    else { return false }

    var entries = Array(kept)
    if !undelivered.isEmpty { entries.append(.undelivered(items: undelivered)) }
    let unansweredWaits = Array(kept).waitsAtLastBoundary.filter { wait in
      !undelivered.contains { HarnessMessages.isAnswer($0, to: wait) }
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
    let index: Int
    let childKind: HarnessAgentKind
    let childEntryCount: Int?
  }

  private static func firstResumptions(
    in entries: ArraySlice<HarnessEntry>
  ) -> [String: Resumption] {
    var resumptions: [String: Resumption] = [:]
    for index in entries.indices {
      guard case .agentResumed(let child, let childKind, _, let count) = entries[index],
        resumptions[child] == nil
      else { continue }
      resumptions[child] = Resumption(index: index, childKind: childKind, childEntryCount: count)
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
    let requested = child.entries[count...].firstIndex { entry in
      guard case .delivered(let items, _) = entry else { return false }
      return items.contains { $0.kind == .fromParent }
    }
    guard let requested else { return true }
    let settings = HarnessRewindSettings(
      rewinding: child, to: requested, kind: resumption.childKind,
      effortPolicy: source.effortPolicy)
    return truncate(child, at: requested, settings: settings)
  }

  private func undeliveredItems(
    of history: HarnessSessionHistory, from index: Int, resumptions: [String: Resumption]
  ) -> [HarnessDelivery]? {
    guard case .delivered(let selected, _) = history.entries[index] else { return nil }
    let kept = Array(history.entries[..<index])
    let unseen = kept.entriesSinceContextEnd.flatMap { entry -> [HarnessDeliveredItem] in
      if case .delivered(let items, _) = entry { items } else { [] }
    }
    var moved: [HarnessDelivery?] =
      unseen.restoredDeliveries + kept.lastUndelivered + selected.restoredDeliveries

    for report in reports(to: history) where report.deliveryIndex > index {
      guard let childId = report.childId, !removedSessionIds.contains(childId) else { continue }
      if let resumption = resumptions[childId], report.deliveryIndex > resumption.index {
        guard let position = report.positionInChild,
          position < resumption.childEntryCount ?? 0
        else { continue }
      }
      moved.append(report.delivery)
    }
    guard moved.allSatisfy({ $0 != nil }) else { return nil }
    return moved.compactMap { $0 }.reduce(into: []) { deliveries, delivery in
      if !deliveries.contains(delivery) { deliveries.append(delivery) }
    }
  }
}

extension HarnessRewindTruncation {
  private struct Report {
    let childId: String?
    let kind: HarnessDeliveryKind
    let delivery: HarnessDelivery?
    let deliveryIndex: Int
    var positionInChild: Int?
  }

  private func reports(to parent: HarnessSessionHistory) -> [Report] {
    var reports: [Report] = []
    for (index, entry) in parent.entries.enumerated() {
      guard case .delivered(let items, _) = entry else { continue }
      for item in items where item.kind.isFromChild {
        reports.append(
          Report(
            childId: HarnessMessages.extractLeadingSessionId(from: item.summary), kind: item.kind,
            delivery: HarnessDelivery(restoring: item), deliveryIndex: index))
      }
    }
    for delivery in parent.inbox where delivery.kind.isFromChild {
      reports.append(
        Report(
          childId: HarnessMessages.extractLeadingSessionId(from: delivery.summary),
          kind: delivery.kind, delivery: delivery, deliveryIndex: .max))
    }
    var remaining = histories.filter { $0.parentId == parent.id }.reduce(
      into: [String: [(kind: HarnessDeliveryKind, index: Int)]]()
    ) { $0[$1.id] = Self.reportEvents(in: $1.entries) }
    for index in reports.indices.reversed() {
      guard let childId = reports[index].childId else { continue }
      while let event = remaining[childId]?.popLast() {
        guard event.kind == reports[index].kind else { continue }
        reports[index].positionInChild = event.index
        break
      }
    }
    return reports
  }

  private static func reportEvents(
    in entries: [HarnessEntry]
  ) -> [(kind: HarnessDeliveryKind, index: Int)] {
    var events: [(kind: HarnessDeliveryKind, index: Int)] = []
    var heldIndex: Int?
    for (index, entry) in entries.enumerated() {
      switch entry {
      case .askParentAccepted:
        events.append((.childQuestion, index))
      case .outcome(.completed(_, let reportedTo, let held, _)):
        if held {
          heldIndex = index
        } else if reportedTo != nil {
          events.append((.childDone, index))
          heldIndex = nil
        }
      case .outcome(.failed):
        events.append((.childFailed, index))
        heldIndex = nil
      case .outcome(.cancelled), .cancelled:
        if heldIndex != nil { events.append((.childDone, index)) }
        heldIndex = nil
      default:
        continue
      }
    }
    if let heldIndex { events.append((.childDone, heldIndex)) }
    return events
  }
}

extension HarnessDelivery {
  fileprivate init?(restoring item: HarnessDeliveredItem) {
    guard let text = item.text else { return nil }
    self.init(kind: item.kind, summary: item.summary, shown: item.shown, text: text)
  }
}

extension [HarnessDeliveredItem] {
  fileprivate var restoredDeliveries: [HarnessDelivery?] {
    filter(\.kind.isRedeliverable).map(HarnessDelivery.init(restoring:))
  }
}

extension HarnessDeliveryKind {
  fileprivate var isFromChild: Bool {
    self == .childDone || self == .childFailed || self == .childQuestion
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
