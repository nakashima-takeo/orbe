import AppKit
import Foundation

/// ハーネス系設定サブパレットが共有する依存コンテキスト。
@MainActor
struct HarnessSettingsContext {
  /// 既定クリップボード書込先（テスト隔離では `TestIsolation` がケース専用 pasteboard へ差し替える）。
  nonisolated(unsafe) static var defaultPasteboard: NSPasteboard = .general

  let configStore: HarnessConfigStore
  let workspaceId: UUID
  let workspaceName: String
  let repositoryTarget: HarnessRepositoryTarget?
  let adapterResolver: HarnessAdapterResolver
  let adapterCoordinator: HarnessAdapterCoordinator
  let userRoot: URL
  /// デバウンス予約 seam（返り値のクロージャでキャンセル可能）。既定は DispatchWorkItem(main)。
  let scheduleDebounce: (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void
  /// クリップボード書込 seam。既定は `defaultPasteboard`（本番は `NSPasteboard.general`）。
  let copyToClipboard: (String) -> Void
  /// CLI 別モデル候補の軽量解決 seam（ライブ優先・キャッシュ補完、I/O ゼロ）。
  let resolveModelOptions: (HarnessAgentKind) -> HarnessModelCatalogResolvedOptions
  /// 優先順の評価に使う利用枠（nil は利用枠を未取得として扱う）。
  let usageStore: HarnessUsageStore?
  /// 共通ピッカーのモデル候補取得（nil は取得行を出さない）。
  let modelProbeStore: HarnessModelProbeStore?
  /// 優先順・温存・利用枠・切替条件の変更リビジョン。開いている面の再描画契機。
  let policySignals: HarnessFallbackPolicySignals

  init(
    configStore: HarnessConfigStore,
    workspaceId: UUID,
    workspaceName: String,
    repositoryTarget: HarnessRepositoryTarget?,
    adapterResolver: HarnessAdapterResolver = HarnessAdapterResolver(),
    adapterCoordinator: HarnessAdapterCoordinator? = nil,
    userRoot: URL = HomeFolder.url,
    scheduleDebounce: @escaping (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void =
      HarnessSettingsContext.defaultScheduleDebounce,
    copyToClipboard: @escaping (String) -> Void = HarnessSettingsContext.defaultCopyToClipboard,
    resolveModelOptions:
      @escaping (HarnessAgentKind) -> HarnessModelCatalogResolvedOptions = { _ in .empty },
    usageStore: HarnessUsageStore? = nil,
    modelProbeStore: HarnessModelProbeStore? = nil,
    policySignals: HarnessFallbackPolicySignals? = nil
  ) {
    self.configStore = configStore
    self.workspaceId = workspaceId
    self.workspaceName = workspaceName
    self.repositoryTarget = repositoryTarget
    self.adapterResolver = adapterResolver
    self.adapterCoordinator =
      adapterCoordinator
      ?? HarnessAdapterCoordinator(
        manager: HarnessAdapterManager(isKindInUse: { _ in false })
      )
    self.userRoot = userRoot
    self.scheduleDebounce = scheduleDebounce
    self.copyToClipboard = copyToClipboard
    self.resolveModelOptions = resolveModelOptions
    self.usageStore = usageStore
    self.modelProbeStore = modelProbeStore
    self.policySignals = policySignals ?? HarnessFallbackPolicySignals()
  }

  /// パレット 1 開封ごとのセッション（入口配列）を生成する。
  func makeSession() -> HarnessSettingsSession {
    HarnessSettingsSession(context: self)
  }

  /// このコンテキストが所有する `adapterResolver` と `resolveModelOptions` を結合して統合カタログを返す。
  func modelCatalog(settings: EffectiveSettings) -> HarnessModelCatalogSnapshot {
    HarnessModelCatalog.snapshot(
      settings: settings,
      adapterResolver: adapterResolver,
      resolveOptions: resolveModelOptions
    )
  }

  /// 優先順の評価材料。切替条件は `conditions`（編集中スコープの実効設定）から、温存は設定 DB から読む。
  func fallbackPolicy(
    conditions: EffectiveSettings,
    adapterStatuses: [HarnessAgentKind: HarnessAdapterStatus]?
  ) -> HarnessFallbackPolicyContext {
    HarnessFallbackPolicyContext(
      threshold: conditions.harnessFallbackThreshold,
      overagePolicy: conditions.harnessFallbackOverage,
      reservedPools: configStore.reservedPools,
      quotasByKind: usageStore?.quotasByKind ?? [:],
      adapterStatuses: adapterStatuses,
      now: usageStore?.now() ?? Date())
  }

  /// 合成プレビューで使用する実行用カタログ読込（開封時に解決済みの `repositoryTarget` へ固定し、
  /// 対象未解決のときはユーザー層だけを読む）。
  func loadRuntimeCatalog(config: HarnessConfigSnapshot) -> HarnessExtensionRuntimeLoadResult {
    if let repositoryTarget {
      return HarnessExtensionCatalogLoader.loadRuntime(
        userRoot: userRoot,
        repositoryTarget: repositoryTarget,
        policy: config.extensionCatalogPolicy(target: repositoryTarget, workspaceId: workspaceId))
    }
    let workspaceId = workspaceId
    return HarnessExtensionCatalogLoader.loadRuntime(
      userRoot: userRoot, repositoryPath: nil,
      policyForTarget: { config.extensionCatalogPolicy(target: $0, workspaceId: workspaceId) })
  }

  /// 設定確認用の全件読込の入力（開封時に解決済みの `repositoryTarget` へ固定する）。
  func extensionScanRequest(config: HarnessConfigSnapshot) -> HarnessExtensionScanRequest {
    HarnessExtensionScanRequest(
      userRoot: userRoot, repositoryTarget: repositoryTarget, workspaceId: workspaceId,
      config: config)
  }

  /// サブパレット共通のヘッダ右端ピル（解決済み対象名、または未解決ラベル）。
  func targetHeaderPill(l10n: LocalizationStore) -> PaletteModel.HeaderPill {
    guard let name = sanitizedTargetName else {
      return PaletteModel.HeaderPill(label: l10n.string(.settingsHarnessTargetUnresolved))
    }
    return PaletteModel.HeaderPill(label: name)
  }

  var sanitizedWorkspaceName: String {
    let sanitized = HarnessTextSanitizer.sanitizeTitle(workspaceName, limit: 80)
    return sanitized.isEmpty ? "-" : sanitized
  }

  var sanitizedTargetName: String? {
    guard let target = repositoryTarget else { return nil }
    let sanitized = HarnessTextSanitizer.sanitizeApprovalIdentifier(target.displayName, limit: 80)
    return sanitized.isEmpty ? "/" : sanitized
  }

  nonisolated static func abbreviateHomePath(_ path: String) -> String {
    let abbreviated = (path as NSString).abbreviatingWithTildeInPath
    return HarnessTextSanitizer.sanitizeApprovalIdentifier(abbreviated, limit: 1_024)
  }

  static func sanitizedStoreError(_ error: Error, l10n: LocalizationStore) -> String {
    HarnessTextSanitizer.sanitizeErrorMessage(
      error.localizedDescription, fallback: l10n.string(.settingsHarnessErrSaveFailed))
  }

  static func formatMiBRoundedUp(bytes: Int) -> String {
    let hundredths = ceil(Double(bytes) * 100.0 / Double(HarnessInstructionText.maxBytes))
    return String(format: "%.2f", hundredths / 100.0)
  }

  nonisolated static func defaultScheduleDebounce(
    delay: TimeInterval,
    action: @escaping @MainActor () -> Void
  ) -> () -> Void {
    let work = DispatchWorkItem {
      MainActor.assumeIsolated { action() }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    return { work.cancel() }
  }

  nonisolated static func defaultCopyToClipboard(_ text: String) {
    MainActor.assumeIsolated {
      let pasteboard = defaultPasteboard
      pasteboard.clearContents()
      pasteboard.setString(text, forType: .string)
    }
  }
}

/// 設定パレット 1 インスタンスごとのハーネスの入口配列と拡張カタログ要約を所有する。
@MainActor
final class HarnessSettingsSession {
  let context: HarnessSettingsContext
  let extensionSummary: HarnessExtensionSummarySession
  private(set) lazy var entries: [SettingsSubpaletteEntry] = makeEntries()

  init(context: HarnessSettingsContext) {
    self.context = context
    self.extensionSummary = HarnessExtensionSummarySession(context: context)
  }

  private func makeEntries() -> [SettingsSubpaletteEntry] {
    let ctx = context
    let local = [
      SettingsSubpaletteEntry(
        id: .harnessInstructions,
        labelKey: .settingsHarnessInstructionsLabel,
        makeController: { host in
          HarnessInstructionsSubpaletteController(context: ctx, host: host)
        }
      ),
      SettingsSubpaletteEntry(
        id: .harnessSharedRules,
        labelKey: .settingsHarnessSharedRulesLabel,
        makeController: { host in
          HarnessSharedRulesSubpaletteController(context: ctx, host: host)
        }
      ),
    ]
    return local + makeExtensionEntries() + [
      SettingsSubpaletteEntry(
        id: .harnessAdapters,
        labelKey: .harnessAdapterLabel,
        makeController: { host in
          HarnessAdaptersSubpaletteController(context: ctx, host: host)
        }
      ),
      SettingsSubpaletteEntry(
        id: .harnessPromptPreview,
        labelKey: .settingsHarnessPreviewLabel,
        makeController: { host in
          HarnessPromptPreviewSubpaletteController(context: ctx, host: host)
        }
      ),
    ]
  }

  /// `.orbe/` とユーザー層の拡張（リポジトリの信頼・プラグイン・ローカル単発）。補足は開封時の非同期要約から出す。
  private func makeExtensionEntries() -> [SettingsSubpaletteEntry] {
    let ctx = context
    let summary = extensionSummary
    return [
      SettingsSubpaletteEntry(
        id: .harnessRepositoryTrust,
        labelKey: .settingsHarnessRepoTrustLabel,
        detail: { l10n in
          MainActor.assumeIsolated { summary.repositoryTrustDetail(l10n: l10n) }
        },
        makeController: { host in
          HarnessRepoTrustSubpaletteController(context: ctx, host: host, summary: summary)
        }
      ),
      SettingsSubpaletteEntry(
        id: .harnessPlugins,
        labelKey: .settingsHarnessPluginsLabel,
        detail: { l10n in
          MainActor.assumeIsolated { summary.pluginsDetail(l10n: l10n) }
        },
        makeController: { host in
          HarnessPluginsSubpaletteController(context: ctx, host: host, summary: summary)
        }
      ),
      SettingsSubpaletteEntry(
        id: .harnessStandalone,
        labelKey: .settingsHarnessStandaloneLabel,
        detail: { l10n in
          MainActor.assumeIsolated { summary.standaloneDetail(l10n: l10n) }
        },
        makeController: { host in
          HarnessStandaloneSubpaletteController(context: ctx, host: host, summary: summary)
        }
      ),
    ]
  }
}
