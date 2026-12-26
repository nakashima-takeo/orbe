import Foundation

extension HarnessHubRegistry {
  struct QuotaModelHintsObservation: Equatable {
    let global: HarnessQuotaModelHints
    let byHub: [ObjectIdentifier: HarnessQuotaModelHints]
  }

  func liveModelChoice(
    for kind: HarnessAgentKind,
    excluding excluded: HarnessHub? = nil
  ) -> HarnessModelChoice? {
    for hub in orderedActiveHubs(excluding: excluded) {
      if let choice = readyModelChoice(in: hub, for: kind) { return choice }
    }
    return nil
  }

  func quotaModelHints(preferredHub: HarnessHub? = nil) -> HarnessQuotaModelHints {
    if let hub = preferredHub, !hub.closing,
      let choice = modelChoiceInHub(hub, for: .claude)
    {
      return HarnessQuotaModelHints(claudeChoice: choice)
    }
    if let live = liveModelChoice(for: .claude, excluding: preferredHub) {
      return HarnessQuotaModelHints(claudeChoice: live)
    }
    return HarnessQuotaModelHints(claudeChoice: cachedModelChoice(for: .claude))
  }

  func captureQuotaModelHintsObservation() -> QuotaModelHintsObservation {
    let global = quotaModelHints(preferredHub: nil)
    var byHub: [ObjectIdentifier: HarnessQuotaModelHints] = [:]
    for hub in activeHubs where !hub.closing {
      byHub[ObjectIdentifier(hub)] = quotaModelHints(preferredHub: hub)
    }
    return QuotaModelHintsObservation(global: global, byHub: byHub)
  }

  func emitQuotaModelHintsChangeIfNeeded() {
    let prev = lastObservedQuotaModelHints
    let next = captureQuotaModelHintsObservation()
    lastObservedQuotaModelHints = next
    let changed =
      next.global != prev.global
      || next.byHub.contains { id, hints in (prev.byHub[id] ?? prev.global) != hints }
    guard changed else { return }
    onQuotaModelHintsChanged?(.claude)
  }

  func activeQuotaCapableConnection(for kind: HarnessAgentKind) -> HarnessACPConnection? {
    for hub in activeHubs {
      if let conn = hub.quotaCapableConnection(for: kind) { return conn }
    }
    return nil
  }

  private func orderedActiveHubs(excluding excluded: HarnessHub? = nil) -> [HarnessHub] {
    activeHubs
      .filter { !$0.closing && $0 !== excluded }
      .sorted { lhs, rhs in
        if lhs.updatedAt != rhs.updatedAt {
          return lhs.updatedAt > rhs.updatedAt
        }
        return lhs.conversationId < rhs.conversationId
      }
  }

  private func readyModelChoice(in hub: HarnessHub, for kind: HarnessAgentKind)
    -> HarnessModelChoice?
  {
    let root = hub.rootSession
    if root.kind == kind, root.process == .ready,
      let choice = root.currentModelChoice, !choice.options.isEmpty
    {
      return choice
    }
    let children = hub.sessionList
      .filter { !$0.isRoot && $0.kind == kind && $0.process == .ready }
      .sorted { $0.seq > $1.seq }
    for session in children {
      if let choice = session.currentModelChoice, !choice.options.isEmpty { return choice }
    }
    return nil
  }

  private func modelChoiceInHub(_ hub: HarnessHub, for kind: HarnessAgentKind)
    -> HarnessModelChoice?
  {
    if let verified = hub.verifiedModelChoice(for: kind) { return verified }
    if let ready = readyModelChoice(in: hub, for: kind) { return ready }
    let root = hub.rootSession
    if root.kind == kind, root.process != .ready,
      let choice = root.currentModelChoice, !choice.options.isEmpty
    {
      return choice
    }
    let children = hub.sessionList
      .filter { !$0.isRoot && $0.kind == kind && $0.process != .ready }
      .sorted { $0.seq > $1.seq }
    for session in children {
      if let choice = session.currentModelChoice, !choice.options.isEmpty { return choice }
    }
    return nil
  }
}
