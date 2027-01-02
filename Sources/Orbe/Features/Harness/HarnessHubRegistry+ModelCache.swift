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

  func retains(_ other: Self) -> Bool {
    switch (self, other) {
    case (.probe(let a, _), .probe(let b, _)),
      (.probe(let a, _), .conversation(let b, _)),
      (.conversation(let a, _), .probe(let b, _)),
      (.conversation(let a, _), .conversation(let b, _)):
      !a.hasSameTarget(as: b)
    case (.stored, _), (_, .stored):
      false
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
    validity: HarnessCacheValidityScope = .all
  ) -> HarnessModelCacheCommitResult {
    let existing = HarnessModelCatalog.resolveOptions(
      for: kind, hubRegistry: self, source: source)
    guard !existing.preservesModels(over: origin) else { return .preservedAuthoritative }
    guard !choice.configId.isEmpty else { return .failed }
    guard store?.updateModelCache(kind: kind, choice: choice) != false else { return .failed }
    cache(choice, for: kind, from: source.map { .probe($0, validity: validity) } ?? .stored)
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
