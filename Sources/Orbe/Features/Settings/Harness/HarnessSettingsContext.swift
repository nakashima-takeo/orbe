import Foundation

@MainActor
struct HarnessSettingsContext {
  let configStore: HarnessConfigStore
  let workspaceId: UUID
  let workspaceName: String
  let repositoryTarget: HarnessRepositoryTarget?
  let folder: String
  let adapterResolver: HarnessAdapterResolver
  let adapterCoordinator: HarnessAdapterCoordinator
  let pluginCoordinator: HarnessPluginCoordinator
  let choosePluginFolder: () -> URL?
  let userRoot: URL
  let scheduleDebounce: (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void
  let copyToClipboard: (String) -> Void
  let resolveModelOptions: (HarnessAgentKind) -> HarnessModelCatalogResolvedOptions
  let resolveQuotaModelHints: @MainActor () -> HarnessQuotaModelHints
  let usageStore: HarnessUsageStore?
  let modelProbeStore: HarnessModelProbeStore?
  let policySignals: HarnessFallbackPolicySignals

  init(
    configStore: HarnessConfigStore,
    workspaceId: UUID,
    workspaceName: String,
    repositoryTarget: HarnessRepositoryTarget?,
    folder: String = "",
    adapterResolver: HarnessAdapterResolver = HarnessAdapterResolver(),
    adapterCoordinator: HarnessAdapterCoordinator? = nil,
    pluginCoordinator: HarnessPluginCoordinator? = nil,
    choosePluginFolder: @escaping () -> URL? = { nil },
    userRoot: URL = HomeFolder.url,
    scheduleDebounce: @escaping (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void =
      HarnessSettingsContext.defaultScheduleDebounce,
    copyToClipboard: @escaping (String) -> Void = HarnessSettingsContext.defaultCopyToClipboard,
    resolveModelOptions:
      @escaping (HarnessAgentKind) -> HarnessModelCatalogResolvedOptions = { _ in .empty },
    resolveQuotaModelHints: @escaping @MainActor () -> HarnessQuotaModelHints = { .empty },
    usageStore: HarnessUsageStore? = nil,
    modelProbeStore: HarnessModelProbeStore? = nil,
    policySignals: HarnessFallbackPolicySignals? = nil
  ) {
    self.configStore = configStore
    self.workspaceId = workspaceId
    self.workspaceName = workspaceName
    self.repositoryTarget = repositoryTarget
    self.folder = folder
    self.adapterResolver = adapterResolver
    self.adapterCoordinator =
      adapterCoordinator
      ?? HarnessAdapterCoordinator(
        manager: HarnessAdapterManager(isKindInUse: { _ in false })
      )
    self.pluginCoordinator =
      pluginCoordinator
      ?? HarnessPluginCoordinator(
        configStore: configStore, packageUsage: HarnessPluginPackageUsage(),
        hasUsableDatabases: { configStore.isAvailable })
    self.choosePluginFolder = choosePluginFolder
    self.userRoot = userRoot
    self.scheduleDebounce = scheduleDebounce
    self.copyToClipboard = copyToClipboard
    self.resolveModelOptions = resolveModelOptions
    self.resolveQuotaModelHints = resolveQuotaModelHints
    self.usageStore = usageStore
    self.modelProbeStore = modelProbeStore
    self.policySignals = policySignals ?? HarnessFallbackPolicySignals()
  }

  func makeSession() -> HarnessSettingsSession {
    HarnessSettingsSession(context: self)
  }

  func modelCatalog(settings: EffectiveSettings) -> HarnessModelCatalogSnapshot {
    HarnessModelCatalog.snapshot(
      settings: settings,
      adapterResolver: adapterResolver,
      installingKinds: adapterCoordinator.installingKinds,
      resolveOptions: resolveModelOptions
    )
  }

  func fallbackPolicy(
    settings: EffectiveSettings,
    adapterStatuses: [HarnessAgentKind: HarnessAdapterStatus]?
  ) -> HarnessFallbackPolicyContext {
    HarnessFallbackPolicyContext(
      threshold: settings.harnessFallbackThreshold,
      overagePolicy: settings.harnessFallbackOverage,
      reservedPools: configStore.reservedPools,
      quotasByKind: usageStore?.launchQuotas(
        agyCommand: settings[SettingKeys.harnessAdapterCommand(for: .agy)], cwd: folder) ?? [:],
      adapterStatuses: adapterStatuses,
      modelHints: resolveQuotaModelHints(),
      now: usageStore?.now() ?? Date())
  }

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

  func extensionScanRequest(config: HarnessConfigSnapshot) -> HarnessExtensionScanRequest {
    HarnessExtensionScanRequest(
      userRoot: userRoot, repositoryTarget: repositoryTarget, workspaceId: workspaceId,
      config: config)
  }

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
    if case HarnessConfigStoreError.invalidFallbackNote(let noteError) = error {
      return noteError.message(l10n)
    }
    if let error = error as? HarnessPluginError { return error.message(l10n.language) }
    return HarnessTextSanitizer.sanitizeErrorMessage(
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
      AppPasteboard.copy(text)
    }
  }
}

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
        id: .harnessFallback,
        labelKey: .settingsHarnessFallback,
        searchKeywordKeys: [.settingsHarnessFallbackThreshold, .settingsHarnessFallbackOverage],
        detail: { l10n in
          MainActor.assumeIsolated {
            ctx.configStore.isAvailable
              ? HarnessFallbackPriorityRows.summary(
                ctx.configStore.snapshot().globalFallbackPriority, l10n: l10n)
              : l10n.string(.settingsHarnessFallbackDbUnavailable)
          }
        },
        makeController: { host in
          HarnessFallbackSubpaletteController(context: ctx, host: host)
        }
      ),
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
