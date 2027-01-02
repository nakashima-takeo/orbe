import Foundation

struct HarnessModelCatalogOption: Equatable, Sendable, Identifiable {
  let value: String
  let displayName: String
  let displayValue: String

  var id: String { value }
}

enum HarnessModelCatalogOptionSource: Equatable, Sendable {
  case live
  case cached
  case none
}

struct HarnessModelCatalogResolvedOptions: Equatable, Sendable {
  let source: HarnessModelCatalogOptionSource
  let options: [HarnessModelCatalogOption]
  let currentModel: String?
  let quotaHints: HarnessQuotaModelHints

  static let empty = HarnessModelCatalogResolvedOptions(source: .none, options: [])

  init(
    source: HarnessModelCatalogOptionSource,
    options: [HarnessModelCatalogOption],
    currentModel: String? = nil, quotaHints: HarnessQuotaModelHints = .empty
  ) {
    self.quotaHints = quotaHints
    if source == .none || options.isEmpty {
      self.source = .none
      self.options = []
      self.currentModel = nil
    } else {
      self.source = source
      self.options = options
      self.currentModel = currentModel
    }
  }

  var modelNames: [String] { options.map(\.value) }

  func overridingQuotaHints(with choice: HarnessModelChoice) -> Self {
    Self(
      source: source, options: options, currentModel: currentModel,
      quotaHints: quotaHints.overriding(with: choice))
  }

  func preservesModels(over origin: HarnessModelCacheOrigin) -> Bool {
    source == .live || (origin == .cliModels && currentModel != nil)
  }

  func applying(_ probe: HarnessModelProbeResult?) -> Self {
    switch probe {
    case .fetched(let choice, let origin, _):
      return preservesModels(over: origin) ? self : Self(source: .cached, choice: choice)
    case .alreadyAvailable(let choice, _):
      return options.isEmpty ? Self(source: .cached, choice: choice) : self
    case .failed, .invalidated, nil: return self
    }
  }

  init(source: HarnessModelCatalogOptionSource, choice: HarnessModelChoice?) {
    let current = choice?.currentValue ?? ""
    self.init(
      source: source,
      options: HarnessModelCatalog.sanitizeOptions(from: choice),
      currentModel: HarnessIdentifier.isValidModelName(current) ? current : nil,
      quotaHints: HarnessQuotaModelHints(claudeChoice: choice))
  }
}

struct HarnessModelCatalogEntry: Equatable, Sendable, Identifiable {
  let kind: HarnessAgentKind
  let adapterStatus: HarnessAdapterStatus
  let resolvedOptions: HarnessModelCatalogResolvedOptions
  let isCurrentRoot: Bool

  var id: HarnessAgentKind { kind }
  var optionSource: HarnessModelCatalogOptionSource { resolvedOptions.source }
  var options: [HarnessModelCatalogOption] { resolvedOptions.options }
  var currentModel: String? { resolvedOptions.currentModel }
  var hasAuthoritativeCache: Bool { optionSource == .cached && currentModel != nil }
  var isAdapterAvailable: Bool { adapterStatus.isAvailable }
  var adapterError: HarnessAdapterError? { adapterStatus.resolutionError }
  var requiresAdapterSetup: Bool { !adapterStatus.isAvailable }
  var isUncachedAvailable: Bool {
    adapterStatus.isAvailable && optionSource == .none && !isCurrentRoot
  }
}

struct HarnessModelCatalogSnapshot: Equatable, Sendable {
  let entries: [HarnessModelCatalogEntry]

  func entry(for kind: HarnessAgentKind) -> HarnessModelCatalogEntry {
    if let matched = entries.first(where: { $0.kind == kind }) {
      return matched
    }
    preconditionFailure("HarnessModelCatalogSnapshot missing entry for \(kind)")
  }
}

extension HarnessSession {
  func matchesModelSource(
    _ source: HarnessProbeSource?, requiresValidCache: Bool = false
  ) -> Bool {
    guard let source else { return true }
    guard let connection, connection.probeSource.hasSameTarget(as: source) else { return false }
    return !requiresValidCache || connection.cacheValidity.contains(source.workspaceId)
  }
}

enum HarnessModelCatalog {
  static let maxOptions = 200

  static func sanitizeOptions(from choice: HarnessModelChoice?) -> [HarnessModelCatalogOption] {
    guard let rawOptions = choice?.options, !rawOptions.isEmpty else { return [] }
    var seen: Set<String> = []
    var result: [HarnessModelCatalogOption] = []
    result.reserveCapacity(min(rawOptions.count, maxOptions))
    for option in rawOptions {
      guard HarnessIdentifier.isValidModelName(option.value) else { continue }
      guard seen.insert(option.value).inserted else { continue }
      let safeValue = TextSanitizer.sanitizeTitle(option.value, limit: 120)
      guard !safeValue.isEmpty else { continue }
      let safeName = TextSanitizer.sanitizeTitle(option.name, limit: 120)
      let displayName = safeName.isEmpty ? safeValue : safeName
      result.append(
        HarnessModelCatalogOption(
          value: option.value,
          displayName: displayName,
          displayValue: safeValue
        )
      )
      if result.count >= maxOptions { break }
    }
    return result
  }

  @MainActor
  static func resolveOptions(
    for kind: HarnessAgentKind,
    hubRegistry: HarnessHubRegistry,
    currentHub: HarnessHub? = nil,
    source: HarnessProbeSource? = nil,
    probe: HarnessModelProbeResult? = nil
  ) -> HarnessModelCatalogResolvedOptions {
    let activeCurrentHub = currentHub.flatMap { $0.closing ? nil : $0 }
    if let current = activeCurrentHub, current.rootSession.kind == kind,
      current.rootSession.connection == nil
        || current.rootSession.matchesModelSource(source, requiresValidCache: true)
    {
      guard current.rootSession.process == .ready else { return .empty }
      let resolved = HarnessModelCatalogResolvedOptions(
        source: .live, choice: current.rootSession.currentModelChoice)
      let effectiveSource = source ?? current.rootSession.connection?.probeSource
      if kind == .claude, let effectiveSource,
        let verified = current.verifiedModelChoice(for: kind, validFor: effectiveSource),
        !verified.options.isEmpty
      {
        return resolved.overridingQuotaHints(with: verified)
      }
      return resolved
    }

    var live: HarnessModelCatalogResolvedOptions?
    if let current = activeCurrentHub {
      live = firstLiveOptions(
        in: current, kind: kind, source: source, rootFirst: false, requiresValidCache: true)
    }
    if live == nil {
      for hub in hubRegistry.orderedActiveHubs(for: kind, excluding: activeCurrentHub) {
        if let found = firstLiveOptions(
          in: hub, kind: kind, source: source, rootFirst: true, requiresValidCache: true)
        {
          live = found
          break
        }
      }
    }

    if kind == .claude, let source,
      let verified = activeCurrentHub?.verifiedModelChoice(for: kind, validFor: source)
    {
      let resolved = HarnessModelCatalogResolvedOptions(
        source: live != nil ? .live : .cached, choice: verified)
      if !resolved.options.isEmpty { return resolved }
    }
    if let live { return live }

    let cached = HarnessModelCatalogResolvedOptions(
      source: .cached, choice: hubRegistry.cachedModelChoice(for: kind, validFor: source))
    return cached.options.isEmpty ? cached.applying(probe) : cached
  }

  @MainActor
  static func resolveAgentOptions(
    for kind: HarnessAgentKind,
    caller: HarnessSession,
    hub: HarnessHub,
    hubRegistry: HarnessHubRegistry?,
    source: HarnessProbeSource? = nil
  ) -> HarnessModelCatalogResolvedOptions {
    var live: HarnessModelCatalogResolvedOptions?
    if caller.kind == kind, caller.process == .ready,
      caller.matchesModelSource(source, requiresValidCache: true)
    {
      let callerLive = HarnessModelCatalogResolvedOptions(
        source: .live, choice: caller.currentModelChoice)
      if !callerLive.options.isEmpty { live = callerLive }
    }
    if live == nil {
      live = firstLiveOptions(
        in: hub, kind: kind, source: source, rootFirst: true, requiresValidCache: true)
    }
    if live == nil, let hubRegistry {
      for other in hubRegistry.orderedActiveHubs(for: kind, excluding: hub) {
        if let found = firstLiveOptions(
          in: other, kind: kind, source: source, rootFirst: true, requiresValidCache: true)
        {
          live = found
          break
        }
      }
    }
    if kind == .claude, let source, !hub.closing,
      let verified = hub.verifiedModelChoice(for: kind, validFor: source)
    {
      let resolved = HarnessModelCatalogResolvedOptions(
        source: live != nil ? .live : .cached, choice: verified)
      if !resolved.options.isEmpty { return resolved }
    }
    if let live { return live }
    guard let hubRegistry else { return .empty }
    return HarnessModelCatalogResolvedOptions(
      source: .cached, choice: hubRegistry.cachedModelChoice(for: kind, validFor: source))
  }

  static func snapshot(
    settings: EffectiveSettings,
    adapterResolver: HarnessAdapterResolver,
    installingKinds: Set<HarnessAgentKind>,
    resolveOptions: (HarnessAgentKind) -> HarnessModelCatalogResolvedOptions,
    currentRootKind: HarnessAgentKind? = nil
  ) -> HarnessModelCatalogSnapshot {
    build(
      adapterStatuses: adapterResolver.inspectAll(
        settings: settings, installingKinds: installingKinds),
      resolvedOptions: Dictionary(
        uniqueKeysWithValues: HarnessAgentKind.allCases.map { ($0, resolveOptions($0)) }),
      currentRootKind: currentRootKind
    )
  }

  @MainActor
  static func snapshot(
    adapterStatuses: [HarnessAgentKind: HarnessAdapterStatus],
    hubRegistry: HarnessHubRegistry,
    currentHub: HarnessHub?,
    source: (HarnessAgentKind) -> HarnessProbeSource
  ) -> HarnessModelCatalogSnapshot {
    let activeCurrentHub = currentHub.flatMap { $0.closing ? nil : $0 }
    var resolved: [HarnessAgentKind: HarnessModelCatalogResolvedOptions] = [:]
    for kind in HarnessAgentKind.allCases {
      resolved[kind] = resolveOptions(
        for: kind, hubRegistry: hubRegistry, currentHub: activeCurrentHub,
        source: activeCurrentHub?.rootSession.kind == kind ? nil : source(kind))
    }
    return build(
      adapterStatuses: adapterStatuses, resolvedOptions: resolved,
      currentRootKind: activeCurrentHub?.rootSession.kind)
  }

  static func build(
    adapterStatuses: [HarnessAgentKind: HarnessAdapterStatus],
    resolvedOptions: [HarnessAgentKind: HarnessModelCatalogResolvedOptions],
    currentRootKind: HarnessAgentKind? = nil
  ) -> HarnessModelCatalogSnapshot {
    let entries = HarnessAgentKind.allCases.map { kind in
      HarnessModelCatalogEntry(
        kind: kind,
        adapterStatus: adapterStatuses[kind] ?? missingAdapterStatus(for: kind),
        resolvedOptions: resolvedOptions[kind] ?? .empty,
        isCurrentRoot: kind == currentRootKind
      )
    }
    return HarnessModelCatalogSnapshot(entries: entries)
  }

  @MainActor
  private static func firstLiveOptions(
    in hub: HarnessHub,
    kind: HarnessAgentKind,
    source: HarnessProbeSource?, rootFirst: Bool, requiresValidCache: Bool = false
  ) -> HarnessModelCatalogResolvedOptions? {
    if rootFirst {
      let root = hub.rootSession
      if root.kind == kind, root.process == .ready,
        root.matchesModelSource(source, requiresValidCache: requiresValidCache)
      {
        let resolved = HarnessModelCatalogResolvedOptions(
          source: .live, choice: root.currentModelChoice)
        if resolved.source != .none { return resolved }
      }
    }
    let matchingSessions = hub.sessionList
      .filter { session in
        if rootFirst, session.isRoot { return false }
        return session.kind == kind && session.process == .ready
          && session.matchesModelSource(source, requiresValidCache: requiresValidCache)
      }
      .sorted { $0.seq > $1.seq }
    for session in matchingSessions {
      let resolved = HarnessModelCatalogResolvedOptions(
        source: .live, choice: session.currentModelChoice)
      if resolved.source != .none { return resolved }
    }
    return nil
  }

  private static func missingAdapterStatus(for kind: HarnessAgentKind) -> HarnessAdapterStatus {
    HarnessAdapterStatus(
      kind: kind,
      customCommand: nil,
      managedState: .notInstalled,
      detectedPath: nil,
      nodeToolchain: HarnessNodeToolchain(node: nil, npm: nil),
      resolution: .failed(.adapterNotInstalled(kind)),
      updateState: nil
    )
  }
}
