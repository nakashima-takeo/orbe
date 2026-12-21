import Foundation

/// モデルカタログが公開する検証・無害化済みの 1 モデル候補。
struct HarnessModelCatalogOption: Equatable, Sendable, Identifiable {
  let value: String
  let displayName: String
  let displayValue: String

  var id: String { value }
}

/// モデル候補の出所。
enum HarnessModelCatalogOptionSource: Equatable, Sendable {
  case live
  case cached
  case none
}

/// `source == .none ⇔ options.isEmpty` を型レベルで不変条件とする候補解決結果。
struct HarnessModelCatalogResolvedOptions: Equatable, Sendable {
  let source: HarnessModelCatalogOptionSource
  let options: [HarnessModelCatalogOption]
  /// ライブ接続中またはキャッシュ済みの現在モデル（`currentValue`。`agy models` 由来の近似には無い）。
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
      currentModel: HarnessCatalogIdentifier.isValidModelName(current) ? current : nil)
  }
}

/// 1 CLI 種別（`claude` / `codex` / `agy`）の統合モデルカタログ要素。
struct HarnessModelCatalogEntry: Equatable, Sendable, Identifiable {
  let kind: HarnessAgentKind
  let adapterStatus: HarnessAdapterStatus
  let resolvedOptions: HarnessModelCatalogResolvedOptions
  let isCurrentRoot: Bool

  var id: HarnessAgentKind { kind }
  var optionSource: HarnessModelCatalogOptionSource { resolvedOptions.source }
  var options: [HarnessModelCatalogOption] { resolvedOptions.options }
  var currentModel: String? { resolvedOptions.currentModel }
  /// 実接続由来の正本（現在モデルあり）がキャッシュから使われているか。
  var hasAuthoritativeCache: Bool { optionSource == .cached && currentModel != nil }
  var isAdapterAvailable: Bool { adapterStatus.isAvailable }
  var adapterError: HarnessAdapterError? { adapterStatus.resolutionError }
  var requiresAdapterSetup: Bool { !adapterStatus.isAvailable }
  /// 導入済みかつ候補未キャッシュの非現在親 CLI（統合モデルポップオーバーでの「既定モデル」表示および見出し「取得」の対象）。
  var isUncachedAvailable: Bool {
    adapterStatus.isAvailable && optionSource == .none && !isCurrentRoot
  }
}

/// 全 3 CLI（`claude` / `codex` / `agy` 固定順）の統合モデルカタログスナップショット。
struct HarnessModelCatalogSnapshot: Equatable, Sendable {
  let entries: [HarnessModelCatalogEntry]

  func entry(for kind: HarnessAgentKind) -> HarnessModelCatalogEntry {
    if let matched = entries.first(where: { $0.kind == kind }) {
      return matched
    }
    preconditionFailure("HarnessModelCatalogSnapshot missing entry for \(kind)")
  }
}

/// 外部プロセスを起動せず、ライブ候補優先・キャッシュ補完・3 CLI アダプタ診断を同期統合する。
enum HarnessModelCatalog {
  static let maxOptions = 200

  /// 外部 ACP アダプタ由来のモデル候補を検証・先勝ち重複排除・200 件上限・無害化して返す。
  static func sanitizeOptions(from choice: HarnessModelChoice?) -> [HarnessModelCatalogOption] {
    guard let rawOptions = choice?.options, !rawOptions.isEmpty else { return [] }
    var seen: Set<String> = []
    var result: [HarnessModelCatalogOption] = []
    result.reserveCapacity(min(rawOptions.count, maxOptions))
    for option in rawOptions {
      guard HarnessCatalogIdentifier.isValidModelName(option.value) else { continue }
      guard seen.insert(option.value).inserted else { continue }
      let safeValue = HarnessTextSanitizer.sanitizeTitle(option.value, limit: 120)
      guard !safeValue.isEmpty else { continue }
      let safeName = HarnessTextSanitizer.sanitizeTitle(option.name, limit: 120)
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

  /// I/O ゼロ・`EffectiveSettings` 非依存の CLI 別モデル候補解決。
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

  /// `Agent` の明示モデルの照合に使う候補。呼び出し元の稼働中の接続 → 同じ会話の稼働中セッション（親を優先し、
  /// 子は新しい順）→ 他の稼働中の会話 → キャッシュの順に、最初に得られた候補を返す（`hubRegistry` が無ければ
  /// 同じ会話までを見る）。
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

  /// 終了処理中でない他の稼働中の会話（更新の新しい順、同時刻は会話 ID 順）。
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

  /// 1 回の `pathProvider()` で全 3 CLI のアダプタ診断を行い、統合スナップショットを構築する。
  static func snapshot(
    settings: EffectiveSettings,
    adapterResolver: HarnessAdapterResolver,
    resolveOptions: (HarnessAgentKind) -> HarnessModelCatalogResolvedOptions,
    currentRootKind: HarnessAgentKind? = nil
  ) -> HarnessModelCatalogSnapshot {
    let shellPATH = adapterResolver.pathProvider()
    var statuses: [HarnessAgentKind: HarnessAdapterStatus] = [:]
    var resolved: [HarnessAgentKind: HarnessModelCatalogResolvedOptions] = [:]
    for kind in HarnessAgentKind.allCases {
      statuses[kind] = adapterResolver.inspect(for: kind, settings: settings, path: shellPATH)
      resolved[kind] = resolveOptions(kind)
    }
    return build(
      adapterStatuses: statuses,
      resolvedOptions: resolved,
      currentRootKind: currentRootKind
    )
  }

  /// 稼働中 `HarnessHubRegistry` と `HarnessAdapterResolver` から統合スナップショットを構築する標準入口。
  @MainActor
  static func snapshot(
    settings: EffectiveSettings,
    adapterResolver: HarnessAdapterResolver,
    hubRegistry: HarnessHubRegistry,
    currentHub: HarnessHub? = nil
  ) -> HarnessModelCatalogSnapshot {
    let activeCurrentHub = currentHub.flatMap { $0.closing ? nil : $0 }
    return snapshot(
      settings: settings,
      adapterResolver: adapterResolver,
      resolveOptions: { kind in
        resolveOptions(for: kind, hubRegistry: hubRegistry, currentHub: activeCurrentHub)
      },
      currentRootKind: activeCurrentHub?.rootSession.kind
    )
  }

  /// ファイルシステム非依存の純粋ビルダー。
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
      activeSource: nil,
      updateState: nil,
      resolutionError: .adapterNotInstalled(kind)
    )
  }
}
