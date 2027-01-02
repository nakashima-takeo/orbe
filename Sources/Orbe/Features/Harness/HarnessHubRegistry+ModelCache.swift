import Foundation

typealias HarnessModelChoiceObserver = (HarnessProbeSource, HarnessModelChoice) -> Void

enum HarnessModelCacheSource: Equatable, Sendable {
  case conversation(HarnessProbeSource)
  case probe(HarnessProbeSource, expiredWorkspaces: Set<UUID> = [], expiredUnscoped: Bool = false)
  case stored

  func retains(_ other: Self) -> Bool {
    switch (self, other) {
    case (.probe(let a, _, _), .probe(let b, _, _)),
      (.probe(let a, _, _), .conversation(let b)),
      (.conversation(let a), .probe(let b, _, _)),
      (.conversation(let a), .conversation(let b)):
      !a.hasSameTarget(as: b)
    case (.stored, _), (_, .stored):
      false
    }
  }

  func isValid(for current: HarnessProbeSource) -> Bool {
    switch self {
    case .conversation(let source): source.hasSameTarget(as: current)
    case .stored: false
    case .probe(let source, let expiredWorkspaces, let expiredUnscoped):
      source.hasSameTarget(as: current)
        && source.globalGeneration == current.globalGeneration
        && !(current.workspaceId.map(expiredWorkspaces.contains) ?? expiredUnscoped)
    }
  }
}

struct HarnessCachedModelChoice: Equatable, Sendable {
  let choice: HarnessModelChoice
  var source: HarnessModelCacheSource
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

  private func cache(
    _ choice: HarnessModelChoice, for kind: HarnessAgentKind, from source: HarnessModelCacheSource
  ) {
    let other = modelCaches[kind]?.filter { source.retains($0.source) } ?? []
    modelCaches[kind] = [HarnessCachedModelChoice(choice: choice, source: source)] + other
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
        if case .conversation(let source) = $0.source {
          return source.customAdapterCommand == nil
        }
        return false
      }
    case .workspaces(let ids, let includeUnscoped, _, let commands):
      for index in cached.indices {
        guard case .probe(let source, let expired, let expiredUnscoped) = cached[index].source
        else { continue }
        guard commands.includes(source.customAdapterCommand) else { continue }
        cached[index].source = .probe(
          source,
          expiredWorkspaces: expired.union(ids),
          expiredUnscoped: expiredUnscoped || includeUnscoped)
      }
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
    expiredWorkspaces: Set<UUID> = [],
    expiredUnscoped: Bool = false
  ) -> HarnessModelCacheCommitResult {
    let existing = HarnessModelCatalog.resolveOptions(
      for: kind, hubRegistry: self, source: source)
    guard !existing.preservesModels(over: origin) else { return .preservedAuthoritative }
    guard !choice.configId.isEmpty else { return .failed }
    guard store?.updateModelCache(kind: kind, choice: choice) != false else { return .failed }
    cache(
      choice, for: kind,
      from: source.map {
        .probe($0, expiredWorkspaces: expiredWorkspaces, expiredUnscoped: expiredUnscoped)
      } ?? .stored)
    if origin == .acp {
      for hub in activeHubs { hub.clearVerifiedModelChoice(for: kind, matching: source) }
    }
    if kind == .claude { emitQuotaModelHintsChangeIfNeeded() }
    return .saved
  }

  func recordSessionModelChoice(_ choice: HarnessModelChoice, from source: HarnessProbeSource) {
    let kind = source.kind
    cache(choice, for: kind, from: .conversation(source))
    onModelCacheUpdated?(source, choice)
    if kind == .claude { emitQuotaModelHintsChangeIfNeeded() }
  }
}
