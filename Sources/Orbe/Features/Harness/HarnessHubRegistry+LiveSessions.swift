import Foundation

extension HarnessHubRegistry {
  struct QuotaModelHintsObservation: Equatable {
    let global: HarnessQuotaModelHints
    let byHub: [ObjectIdentifier: HarnessQuotaModelHints]
    var byConnection: [ObjectIdentifier: [String: HarnessQuotaModelHints]] = [:]
    var byCommand: [String?: HarnessQuotaModelHints] = [:]
  }

  func liveModelChoice(
    for kind: HarnessAgentKind,
    excluding excluded: HarnessHub? = nil, validFor source: HarnessProbeSource? = nil
  ) -> HarnessModelChoice? {
    for hub in orderedActiveHubs(for: kind, excluding: excluded) {
      if let choice = readyModelChoice(in: hub, for: kind, validFor: source) { return choice }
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

  func launchModelHints(
    for source: HarnessProbeSource, hub: HarnessHub? = nil
  ) -> HarnessQuotaModelHints {
    HarnessModelCatalog.resolveOptions(
      for: .claude, hubRegistry: self, currentHub: hub, source: source
    ).quotaHints
  }

  func displayQuotaModelHints(
    for source: HarnessProbeSource, hub: HarnessHub? = nil
  ) -> HarnessQuotaModelHints {
    let activeHub = hub.flatMap { $0.closing ? nil : $0 }
    if let activeHub,
      let hints = HarnessQuotaModelHints.connectedClaude(for: activeHub.rootSession, in: activeHub)
    {
      return hints
    }
    if let activeHub, activeHub.rootSession.kind == .claude {
      if let verified = activeHub.verifiedModelChoice(for: .claude, validFor: source),
        !verified.options.isEmpty
      {
        return HarnessQuotaModelHints(claudeChoice: verified)
      }
      return launchModelHints(for: source)
    }
    return launchModelHints(for: source, hub: activeHub)
  }

  func captureQuotaModelHintsObservation() -> QuotaModelHintsObservation {
    let global = quotaModelHints(preferredHub: nil)
    var byHub: [ObjectIdentifier: HarnessQuotaModelHints] = [:]
    var byConnection: [ObjectIdentifier: [String: HarnessQuotaModelHints]] = [:]
    var byCommand: [String?: HarnessQuotaModelHints] = [:]
    let claudeGeneration = adapterConfiguration?.globalGeneration(for: .claude) ?? 0
    let claudeInstallGeneration = adapterConfiguration?.installationGeneration(for: .claude) ?? 0
    var commands: Set<String?> = []
    for cached in modelCaches[.claude] ?? [] {
      switch cached.source {
      case .conversation(let source), .probe(let source, _):
        commands.insert(source.customAdapterCommand)
      case .stored: break
      }
    }
    for hub in activeHubs where !hub.closing {
      for session in hub.sessionList where session.kind == .claude && session.process == .ready {
        guard let connection = session.connection else { continue }
        commands.insert(connection.probeSource.customAdapterCommand)
        let choice =
          hub.verifiedModelChoice(for: .claude, validFor: connection.probeSource)
          ?? session.currentModelChoice
        byConnection[ObjectIdentifier(hub), default: [:]][session.id] = HarnessQuotaModelHints(
          claudeChoice: choice)
      }
      byHub[ObjectIdentifier(hub)] =
        hub.probeSourceProvider?(.claude).map {
          displayQuotaModelHints(for: $0, hub: hub)
        } ?? quotaModelHints(preferredHub: hub)
    }
    for command in commands {
      let normalized = HarnessProbeSource(
        kind: .claude, workspaceId: nil, customAdapterCommand: command,
        globalGeneration: claudeGeneration, workspaceGeneration: 0,
        installationGeneration: command == nil ? claudeInstallGeneration : 0)
      let hints = launchModelHints(for: normalized)
      if hints != .empty { byCommand[command] = hints }
    }
    return QuotaModelHintsObservation(
      global: global, byHub: byHub,
      byConnection: byConnection, byCommand: byCommand)
  }

  func emitQuotaModelHintsChangeIfNeeded() {
    let prev = lastObservedQuotaModelHints
    let next = captureQuotaModelHintsObservation()
    lastObservedQuotaModelHints = next
    let globalChanged = next.global != prev.global
    let changedHubIds = Set(
      next.byHub.compactMap { id, hints in
        let changed =
          (prev.byHub[id] ?? prev.global) != hints
          || next.byConnection[id]?.contains { session, value in
            (prev.byConnection[id]?[session] ?? prev.byHub[id] ?? prev.global) != value
          } == true
        return changed ? id : nil
      })
    guard globalChanged || prev.byCommand != next.byCommand || !changedHubIds.isEmpty else {
      return
    }
    onQuotaModelHintsChanged?(.claude, changedHubIds)
  }

  func activeQuotaCapableConnection(for kind: HarnessAgentKind) -> HarnessACPConnection? {
    for hub in activeHubs {
      if let conn = hub.quotaCapableConnection(for: kind) { return conn }
    }
    return nil
  }

  func orderedActiveHubs(
    for kind: HarnessAgentKind, excluding excluded: HarnessHub?
  ) -> [HarnessHub] {
    activeHubs
      .filter { !$0.closing && $0 !== excluded }
      .sorted { lhs, rhs in
        let left = lhs.modelChoiceObservationSeqByKind[kind] ?? 0
        let right = rhs.modelChoiceObservationSeqByKind[kind] ?? 0
        if left != right { return left > right }
        return lhs.conversationId < rhs.conversationId
      }
  }

  private func readyModelChoice(
    in hub: HarnessHub, for kind: HarnessAgentKind, validFor source: HarnessProbeSource? = nil
  )
    -> HarnessModelChoice?
  {
    let root = hub.rootSession
    if root.kind == kind, root.process == .ready, root.matchesModelSource(source),
      let choice = root.currentModelChoice, !choice.options.isEmpty
    {
      return choice
    }
    let children = hub.sessionList
      .filter { !$0.isRoot && $0.kind == kind && $0.process == .ready }
      .sorted { $0.seq > $1.seq }
    for session in children where session.matchesModelSource(source) {
      if let choice = session.currentModelChoice, !choice.options.isEmpty { return choice }
    }
    return nil
  }

  private func modelChoiceInHub(_ hub: HarnessHub, for kind: HarnessAgentKind)
    -> HarnessModelChoice?
  {
    let source =
      hub.rootSession.kind == kind
      ? hub.rootSession.connection?.probeSource : hub.probeSourceProvider?(kind)
    if let verified = hub.verifiedModelChoice(for: kind, validFor: source) { return verified }
    return readyModelChoice(in: hub, for: kind, validFor: source)
  }
}
