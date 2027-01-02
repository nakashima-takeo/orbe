import Foundation

typealias HarnessModelChoiceObserver = (HarnessProbeSource, HarnessModelChoice) -> Void

enum HarnessModelCacheSource: Equatable, Sendable {
  case conversation(HarnessProbeSource, validity: HarnessCacheValidityScope = .all)
  case probe(HarnessProbeSource, validity: HarnessCacheValidityScope = .all)
  case stored

  var isEmpty: Bool {
    switch self {
    case .conversation(_, let validity), .probe(_, let validity): validity.isEmpty
    case .stored: false
    }
  }

  func isValid(for current: HarnessProbeSource) -> Bool {
    switch self {
    case .conversation(let source, let validity):
      source.hasSameTarget(as: current) && validity.contains(current.workspaceId)
    case .stored: false
    case .probe(let source, let validity):
      source.hasSameTarget(as: current)
        && source.globalGeneration == current.globalGeneration
        && validity.contains(current.workspaceId)
    }
  }
}

struct HarnessCachedModelChoice: Equatable, Sendable {
  let choice: HarnessModelChoice
  var source: HarnessModelCacheSource
  var recordedAt: ContinuousClock.Instant = .now
}

extension HarnessHubRegistry {
  func cachedModelChoice(
    for kind: HarnessAgentKind, validFor source: HarnessProbeSource? = nil
  ) -> HarnessModelChoice? {
    for cached in modelCaches[kind] ?? [] {
      if let source, !cached.source.isValid(for: source) { continue }
      return cached.choice
    }
    return nil
  }

  private func insertCache(
    _ choice: HarnessModelChoice, for kind: HarnessAgentKind, from entry: HarnessModelCacheSource,
    recordedAt: ContinuousClock.Instant
  ) {
    let other: [HarnessCachedModelChoice]
    switch entry {
    case .stored:
      other = []
    case .conversation(let source, let validity), .probe(let source, let validity):
      other = (modelCaches[kind] ?? []).compactMap { existing in
        switch existing.source {
        case .stored:
          return nil
        case .conversation(let otherSource, let otherValidity):
          guard otherSource.hasSameTarget(as: source) else { return existing }
          let kept = otherValidity.subtracting(validity)
          guard !kept.isEmpty else { return nil }
          return HarnessCachedModelChoice(
            choice: existing.choice, source: .conversation(otherSource, validity: kept),
            recordedAt: existing.recordedAt)
        case .probe(let otherSource, let otherValidity):
          guard otherSource.hasSameTarget(as: source) else { return existing }
          let kept = otherValidity.subtracting(validity)
          guard !kept.isEmpty else { return nil }
          return HarnessCachedModelChoice(
            choice: existing.choice, source: .probe(otherSource, validity: kept),
            recordedAt: existing.recordedAt)
        }
      }
    }
    modelCaches[kind] =
      [HarnessCachedModelChoice(choice: choice, source: entry, recordedAt: recordedAt)] + other
  }

  private func subtractLiveValidity(
    for kind: HarnessAgentKind, matching source: HarnessProbeSource,
    from validity: inout HarnessCacheValidityScope
  ) {
    for hub in activeHubs where !hub.closing {
      for session in hub.sessionList where session.kind == kind && session.process == .ready {
        guard let conn = session.connection, conn.probeSource.hasSameTarget(as: source),
          !HarnessModelCatalog.sanitizeOptions(from: session.currentModelChoice).isEmpty
        else { continue }
        validity = validity.subtracting(conn.cacheValidity)
        if validity.isEmpty { return }
      }
    }
  }

  private func subtractNewerCacheValidity(
    for kind: HarnessAgentKind, matching source: HarnessProbeSource,
    startedAt: ContinuousClock.Instant,
    from validity: inout HarnessCacheValidityScope
  ) {
    for entry in modelCaches[kind] ?? [] where entry.recordedAt > startedAt {
      let entryValidity: HarnessCacheValidityScope
      switch entry.source {
      case .conversation(let entrySource, let scope):
        guard entrySource.hasSameTarget(as: source) else { continue }
        entryValidity = scope
      case .probe(let entrySource, let scope):
        guard entrySource.hasSameTarget(as: source),
          entrySource.globalGeneration == source.globalGeneration
        else { continue }
        entryValidity = scope
      case .stored:
        continue
      }
      validity = validity.subtracting(entryValidity)
      if validity.isEmpty { return }
    }
  }

  private func subtractAuthoritativeCacheValidity(
    for kind: HarnessAgentKind, matching source: HarnessProbeSource,
    from validity: inout HarnessCacheValidityScope
  ) {
    for entry in modelCaches[kind] ?? [] {
      let entryValidity: HarnessCacheValidityScope
      switch entry.source {
      case .conversation(let entrySource, let scope):
        guard entrySource.hasSameTarget(as: source) else { continue }
        entryValidity = scope
      case .probe(let entrySource, let scope):
        guard entrySource.hasSameTarget(as: source),
          entrySource.globalGeneration == source.globalGeneration
        else { continue }
        entryValidity = scope
      case .stored:
        continue
      }
      guard
        HarnessModelCatalogResolvedOptions(source: .cached, choice: entry.choice).currentModel
          != nil
      else { continue }
      validity = validity.subtracting(entryValidity)
      if validity.isEmpty { return }
    }
  }

  func expireModelCache(for kind: HarnessAgentKind, scope: HarnessAdapterInvalidationScope) {
    guard var cached = modelCaches[kind] else { return }
    switch scope {
    case .all:
      cached.removeAll {
        if case .conversation = $0.source { return true }
        return false
      }
    case .installation:
      cached.removeAll {
        if case .conversation(let source, _) = $0.source {
          return source.customAdapterCommand == nil
        }
        return false
      }
    case .globalCommand(_, _, _, let commands), .workspace(_, _, let commands):
      for index in cached.indices {
        switch cached[index].source {
        case .conversation(let source, var validity):
          guard commands.includes(source.customAdapterCommand) else { continue }
          validity.expire(for: scope)
          cached[index].source = .conversation(source, validity: validity)
        case .probe(let source, var validity):
          guard commands.includes(source.customAdapterCommand) else { continue }
          validity.expire(for: scope)
          cached[index].source = .probe(source, validity: validity)
        case .stored:
          continue
        }
      }
      cached.removeAll { $0.source.isEmpty }
    }
    modelCaches[kind] = cached
    if kind == .claude { emitQuotaModelHintsChangeIfNeeded() }
  }

  @discardableResult
  func commitModelCache(
    kind: HarnessAgentKind,
    choice: HarnessModelChoice,
    origin: HarnessModelCacheOrigin,
    source: HarnessProbeSource? = nil,
    validity: HarnessCacheValidityScope = .all,
    startedAt: ContinuousClock.Instant = .now
  ) -> HarnessModelCacheCommitResult {
    guard let source else {
      return commitStoredModelCache(kind: kind, choice: choice, origin: origin)
    }
    var remainingValidity = validity
    subtractLiveValidity(for: kind, matching: source, from: &remainingValidity)
    subtractNewerCacheValidity(
      for: kind, matching: source, startedAt: startedAt, from: &remainingValidity)
    if origin == .cliModels {
      subtractAuthoritativeCacheValidity(for: kind, matching: source, from: &remainingValidity)
    }
    guard !remainingValidity.isEmpty else { return .preservedAuthoritative }
    guard !choice.configId.isEmpty else { return .failed }
    guard store?.updateModelCache(kind: kind, choice: choice) != false else { return .failed }
    insertCache(
      choice, for: kind, from: .probe(source, validity: remainingValidity), recordedAt: startedAt)
    if origin == .acp {
      for hub in activeHubs where remainingValidity.contains(hub.contextWorkspaceId) {
        hub.clearVerifiedModelChoice(for: kind, matching: source)
      }
    }
    if kind == .claude { emitQuotaModelHintsChangeIfNeeded() }
    return .saved
  }

  private func commitStoredModelCache(
    kind: HarnessAgentKind,
    choice: HarnessModelChoice,
    origin: HarnessModelCacheOrigin
  ) -> HarnessModelCacheCommitResult {
    let existing = HarnessModelCatalog.resolveOptions(for: kind, hubRegistry: self, source: nil)
    guard !existing.preservesModels(over: origin) else { return .preservedAuthoritative }
    guard !choice.configId.isEmpty else { return .failed }
    guard store?.updateModelCache(kind: kind, choice: choice) != false else { return .failed }
    insertCache(choice, for: kind, from: .stored, recordedAt: .now)
    if origin == .acp {
      for hub in activeHubs { hub.clearVerifiedModelChoice(for: kind, matching: nil) }
    }
    if kind == .claude { emitQuotaModelHintsChangeIfNeeded() }
    return .saved
  }

  func recordSessionModelChoice(
    _ choice: HarnessModelChoice, from source: HarnessProbeSource,
    validity: HarnessCacheValidityScope = .all,
    recordedAt: ContinuousClock.Instant = .now
  ) {
    guard !validity.isEmpty else { return }
    let kind = source.kind
    insertCache(
      choice, for: kind, from: .conversation(source, validity: validity), recordedAt: recordedAt)
    onModelCacheUpdated?(source, choice)
    if kind == .claude { emitQuotaModelHintsChangeIfNeeded() }
  }
}
