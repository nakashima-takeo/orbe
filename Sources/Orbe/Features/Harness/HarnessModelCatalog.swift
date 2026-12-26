import Foundation

struct HarnessModelCatalogOption: Equatable, Sendable, Identifiable {
  let value: String
  let displayName: String
  let displayValue: String
  let description: String?

  init(value: String, displayName: String, displayValue: String, description: String? = nil) {
    self.value = value
    self.displayName = displayName
    self.displayValue = displayValue
    self.description = description
  }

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

  static let empty = HarnessModelCatalogResolvedOptions(source: .none, options: [])

  init(
    source: HarnessModelCatalogOptionSource,
    options: [HarnessModelCatalogOption],
    currentModel: String? = nil
  ) {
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

  init(source: HarnessModelCatalogOptionSource, choice: HarnessModelChoice?) {
    let current = choice?.currentValue ?? ""
    self.init(
      source: source,
      options: HarnessModelCatalog.sanitizeOptions(from: choice),
      currentModel: HarnessIdentifier.isValidModelName(current) ? current : nil)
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
      let safeValue = HarnessTextSanitizer.sanitizeTitle(option.value, limit: 120)
      guard !safeValue.isEmpty else { continue }
      let safeName = HarnessTextSanitizer.sanitizeTitle(option.name, limit: 120)
      let displayName = safeName.isEmpty ? safeValue : safeName
      let safeDescription: String? = option.description.flatMap { raw in
        let sanitized = HarnessTextSanitizer.sanitizeTitle(raw, limit: 200)
        return sanitized.isEmpty ? nil : sanitized
      }
      result.append(
        HarnessModelCatalogOption(
          value: option.value,
          displayName: displayName,
          displayValue: safeValue,
          description: safeDescription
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
    currentHub: HarnessHub? = nil
  ) -> HarnessModelCatalogResolvedOptions {
    let activeCurrentHub = currentHub.flatMap { $0.closing ? nil : $0 }
    if let current = activeCurrentHub, current.rootSession.kind == kind {
      guard current.rootSession.process == .ready else { return .empty }
      return HarnessModelCatalogResolvedOptions(
        source: .live, choice: current.rootSession.currentModelChoice)
    }

    if let current = activeCurrentHub,
      let live = firstLiveOptions(in: current, kind: kind, rootFirst: false)
    {
      return live
    }

    for hub in otherActiveHubs(in: hubRegistry, excluding: activeCurrentHub) {
      if let live = firstLiveOptions(in: hub, kind: kind, rootFirst: true) {
        return live
      }
    }

    return HarnessModelCatalogResolvedOptions(
      source: .cached, choice: hubRegistry.cachedModelChoice(for: kind))
  }

  @MainActor
  static func resolveAgentOptions(
    for kind: HarnessAgentKind,
    caller: HarnessSession,
    hub: HarnessHub,
    hubRegistry: HarnessHubRegistry?
  ) -> [HarnessModelCatalogOption] {
    if caller.kind == kind, caller.process == .ready {
      let options = sanitizeOptions(from: caller.currentModelChoice)
      if !options.isEmpty { return options }
    }
    if let live = firstLiveOptions(in: hub, kind: kind, rootFirst: true) { return live.options }
    guard let hubRegistry else { return [] }
    for other in otherActiveHubs(in: hubRegistry, excluding: hub) {
      if let live = firstLiveOptions(in: other, kind: kind, rootFirst: true) { return live.options }
    }
    return sanitizeOptions(from: hubRegistry.cachedModelChoice(for: kind))
  }

  @MainActor
  private static func otherActiveHubs(
    in hubRegistry: HarnessHubRegistry, excluding excluded: HarnessHub?
  ) -> [HarnessHub] {
    hubRegistry.activeHubs
      .filter { !$0.closing && $0 !== excluded }
      .sorted { lhs, rhs in
        if lhs.updatedAt != rhs.updatedAt {
          return lhs.updatedAt > rhs.updatedAt
        }
        return lhs.conversationId < rhs.conversationId
      }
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
    settings: EffectiveSettings,
    adapterResolver: HarnessAdapterResolver,
    installingKinds: Set<HarnessAgentKind>,
    hubRegistry: HarnessHubRegistry,
    currentHub: HarnessHub? = nil
  ) -> HarnessModelCatalogSnapshot {
    let activeCurrentHub = currentHub.flatMap { $0.closing ? nil : $0 }
    return snapshot(
      settings: settings,
      adapterResolver: adapterResolver,
      installingKinds: installingKinds,
      resolveOptions: { kind in
        resolveOptions(for: kind, hubRegistry: hubRegistry, currentHub: activeCurrentHub)
      },
      currentRootKind: activeCurrentHub?.rootSession.kind
    )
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
    rootFirst: Bool
  ) -> HarnessModelCatalogResolvedOptions? {
    if rootFirst {
      let root = hub.rootSession
      if root.kind == kind, root.process == .ready {
        let resolved = HarnessModelCatalogResolvedOptions(
          source: .live, choice: root.currentModelChoice)
        if resolved.source != .none { return resolved }
      }
    }
    let matchingSessions = hub.sessionList
      .filter { session in
        if rootFirst, session.isRoot { return false }
        return session.kind == kind && session.process == .ready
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
