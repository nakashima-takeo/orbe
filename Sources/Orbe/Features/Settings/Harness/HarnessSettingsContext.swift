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
  let workspaceRootPath: String
  let tabCwd: String?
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
  /// 前面ライブハーネス入力欄へスキル挿入可能か判定する seam。
  let canInsertIntoComposer: () -> Bool
  /// 前面ライブハーネス入力欄へテキストを前置挿入する seam。
  let insertIntoComposer: (String) -> Bool
  /// 開封時 1 回のバックグラウンドカタログ件数集計 seam。
  let loadCatalogSummaryAsync: @Sendable (HarnessCatalogScanRequest) async -> HarnessCatalogSummary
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
    workspaceRootPath: String,
    tabCwd: String?,
    repositoryTarget: HarnessRepositoryTarget?,
    adapterResolver: HarnessAdapterResolver = HarnessAdapterResolver(),
    adapterCoordinator: HarnessAdapterCoordinator? = nil,
    userRoot: URL = HomeFolder.url,
    scheduleDebounce: @escaping (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void =
      HarnessSettingsContext.defaultScheduleDebounce,
    copyToClipboard: @escaping (String) -> Void = HarnessSettingsContext.defaultCopyToClipboard,
    resolveModelOptions:
      @escaping (HarnessAgentKind) -> HarnessModelCatalogResolvedOptions = { _ in .empty },
    canInsertIntoComposer: @escaping () -> Bool = { false },
    insertIntoComposer: @escaping (String) -> Bool = { _ in false },
    loadCatalogSummaryAsync:
      @escaping @Sendable (HarnessCatalogScanRequest) async -> HarnessCatalogSummary = {
        await HarnessSettingsContext.defaultLoadCatalogSummary($0)
      },
    usageStore: HarnessUsageStore? = nil,
    modelProbeStore: HarnessModelProbeStore? = nil,
    policySignals: HarnessFallbackPolicySignals? = nil
  ) {
    self.configStore = configStore
    self.workspaceId = workspaceId
    self.workspaceName = workspaceName
    self.workspaceRootPath = workspaceRootPath
    self.tabCwd = tabCwd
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
    self.canInsertIntoComposer = canInsertIntoComposer
    self.insertIntoComposer = insertIntoComposer
    self.loadCatalogSummaryAsync = loadCatalogSummaryAsync
    self.usageStore = usageStore
    self.modelProbeStore = modelProbeStore
    self.policySignals = policySignals ?? HarnessFallbackPolicySignals()
  }

  /// パレット 1 開封ごとの可変セッション（非同期件数集計＋入口配列）を生成する。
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
      reservedPools: configStore.isAvailable ? configStore.reservedPools : [],
      quotasByKind: usageStore?.quotasByKind ?? [:],
      adapterStatuses: adapterStatuses,
      now: usageStore?.now() ?? Date())
  }

  /// 非同期集計とスキル・役割サブパレットで共用する全件カタログ読込。
  func loadFullCatalog(config: HarnessConfigSnapshot) -> HarnessCatalog {
    Self.loadFullCatalog(
      HarnessCatalogScanRequest(
        userRoot: userRoot,
        repositoryTarget: repositoryTarget,
        tabCwd: tabCwd,
        workspaceRootPath: workspaceRootPath,
        workspaceId: workspaceId,
        configSnapshot: config))
  }

  /// `repositoryTarget == nil` 時は実効パス経由で読み込み、不正パス時の不完全フラグを実行時と一致させる。
  nonisolated static func loadFullCatalog(
    _ request: HarnessCatalogScanRequest
  ) -> HarnessCatalog {
    if let repositoryTarget = request.repositoryTarget {
      return HarnessCatalogLoader.load(
        userRoot: request.userRoot,
        repositoryTarget: repositoryTarget,
        workspaceId: request.workspaceId,
        config: request.configSnapshot)
    }
    let effectivePath = HarnessRepositoryTarget.effectivePath(
      tabCwd: request.tabCwd, workspaceRootPath: request.workspaceRootPath)
    return HarnessCatalogLoader.load(
      userRoot: request.userRoot,
      repositoryPath: effectivePath,
      workspaceId: request.workspaceId,
      config: request.configSnapshot)
  }

  /// 合成プレビューで使用する実行用カタログ読込（開封時に解決済みの `repositoryTarget` へ固定する）。
  func loadRuntimeCatalog(
    config: HarnessConfigSnapshot
  ) -> HarnessCatalogLoader.RuntimeLoadResult {
    if let repositoryTarget {
      return HarnessCatalogLoader.loadRuntime(
        userRoot: userRoot,
        repositoryTarget: repositoryTarget,
        workspaceId: workspaceId,
        config: config)
    }
    let effectivePath = HarnessRepositoryTarget.effectivePath(
      tabCwd: tabCwd, workspaceRootPath: workspaceRootPath)
    return HarnessCatalogLoader.loadRuntime(
      userRoot: userRoot,
      repositoryPath: effectivePath,
      workspaceId: workspaceId,
      config: config)
  }

  nonisolated static func defaultLoadCatalogSummary(
    _ request: HarnessCatalogScanRequest
  ) async -> HarnessCatalogSummary {
    let detached = Task.detached(priority: .userInitiated) {
      if Task.isCancelled {
        return HarnessCatalogSummary(isConfigAvailable: request.configSnapshot.isAvailable)
      }
      let catalog = loadFullCatalog(request)
      return HarnessCatalogSummary(from: catalog.full)
    }
    return await withTaskCancellationHandler {
      await detached.value
    } onCancel: {
      detached.cancel()
    }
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
