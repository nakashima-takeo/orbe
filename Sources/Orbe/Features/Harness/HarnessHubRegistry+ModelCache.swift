import Foundation

enum HarnessModelCacheSource: Equatable, Sendable {
  case conversation
  case probe(HarnessProbeSource, expiredWorkspaces: Set<UUID> = [])
  case stored

  func isValid(for current: HarnessProbeSource) -> Bool {
    switch self {
    case .conversation: true
    case .stored: false
    case .probe(let source, let expiredWorkspaces):
      source.hasSameTarget(as: current) && source.globalGeneration == current.globalGeneration
        && current.workspaceId.map(expiredWorkspaces.contains) != true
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
    guard let cached = modelCaches[kind] else { return nil }
    if let source, !cached.source.isValid(for: source) { return nil }
    return cached.choice
  }

  func expireModelCache(for kind: HarnessAgentKind, scope: HarnessAdapterInvalidationScope) {
    guard case .workspace(let id, _, _) = scope,
      case .probe(let source, let expired) = modelCaches[kind]?.source
    else { return }
    modelCaches[kind]?.source = .probe(source, expiredWorkspaces: expired.union([id]))
  }

  @discardableResult
  func commitModelCache(
    kind: HarnessAgentKind,
    choice: HarnessModelChoice,
    origin: HarnessModelCacheOrigin,
    source: HarnessProbeSource? = nil
  ) -> HarnessModelCacheCommitResult {
    let existing = HarnessModelCatalog.resolveOptions(
      for: kind, hubRegistry: self, source: source)
    guard !existing.preservesModels(over: origin) else { return .preservedAuthoritative }
    guard !choice.configId.isEmpty else { return .failed }
    guard store?.updateModelCache(kind: kind, choice: choice) != false else { return .failed }
    modelCaches[kind] = HarnessCachedModelChoice(
      choice: choice, source: source.map { HarnessModelCacheSource.probe($0) } ?? .stored)
    if origin == .acp {
      for hub in activeHubs { hub.clearVerifiedModelChoice(for: kind) }
    }
    if kind == .claude { emitQuotaModelHintsChangeIfNeeded() }
    return .saved
  }

  func recordSessionModelChoice(_ choice: HarnessModelChoice, for kind: HarnessAgentKind) {
    modelCaches[kind] = HarnessCachedModelChoice(choice: choice, source: .conversation)
    onModelCacheUpdated?(kind, choice)
    if kind == .claude { emitQuotaModelHintsChangeIfNeeded() }
  }
}
