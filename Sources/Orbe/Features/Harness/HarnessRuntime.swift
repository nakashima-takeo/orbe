import Foundation

/// `WindowController` が所有するハーネス実行基盤と起動時旧世代回収タスクの寿命コンテナ。
@MainActor
final class HarnessRuntime {
  nonisolated let conversationStore: HarnessConversationStore
  nonisolated let configStore: HarnessConfigStore
  nonisolated let hubRegistry: HarnessHubRegistry
  nonisolated let adapterResolver: HarnessAdapterResolver
  nonisolated let adapterManager: HarnessAdapterManager
  nonisolated let adapterCoordinator: HarnessAdapterCoordinator
  /// 3 CLI のプラン使用量（アプリ全体で共有）。
  nonisolated let usageStore: HarnessUsageStore
  /// 未接続の CLI のモデル候補取得（アプリ全体で共有）。
  nonisolated let modelProbeStore: HarnessModelProbeStore
  /// 全会話のライフサイクルフックの実行器（アプリ全体で 1 つ）。
  let hookRunner: HarnessHookRunner
  /// workspace の実効設定（workspace が無ければグローバル）。`ListModels` を呼び出し元の設定で動かす。
  var effectiveSettingsForWorkspace: @MainActor (UUID) -> EffectiveSettings = { _ in
    EffectiveSettings(SettingsLayer())
  }
  /// 前回のタブの一覧を読めた起動か。読めなければ、どの会話がタブにあったか分からない。
  let areSavedTabsKnown: Bool
  /// タブで開いている会話。休眠中のタブも含む。分からなければ nil。
  var conversationsInTabs: @MainActor () -> Set<UUID>? = { nil }
  /// 全 workspace の実効設定。
  var allWorkspaceSettings: @MainActor () -> [EffectiveSettings] = { [] }
  /// 検出できた CLI のアダプタを自動で導入するか。導入は通信を伴い、隔離起動の保存先は使い捨てなので、隔離起動では導入しない。
  var installsAdaptersAutomatically = !StateDir.isIsolated
  /// フォールバックの判定材料（優先順・温存・使用量・切替条件・アダプタ構成）の変更リビジョン。
  let policySignals = HarnessFallbackPolicySignals()
  /// 判定材料の変更を `WindowController` へ伝える（全候補不可バナーの再評価・開いているパレットの同期）。
  var onFallbackPolicyChanged: (@MainActor (HarnessFallbackPolicyChangeReason) -> Void)?
  /// 全候補不可で止まったドラフトの最短回復時刻の再評価の予約。
  let fallbackRecoveryScheduler = HarnessFallbackRecoveryScheduler()
  private var adapterPruneTask: Task<Void, Never>?
  private var didStartLaunchPrune = false

  init(
    conversationStore: HarnessConversationStore,
    configStore: HarnessConfigStore,
    hubRegistry: HarnessHubRegistry,
    adapterResolver: HarnessAdapterResolver,
    adapterManager: HarnessAdapterManager,
    adapterCoordinator: HarnessAdapterCoordinator? = nil,
    usageStore: HarnessUsageStore? = nil,
    modelProbeStore: HarnessModelProbeStore? = nil,
    hookRunner: HarnessHookRunner? = nil,
    areSavedTabsKnown: Bool = true
  ) {
    self.areSavedTabsKnown = areSavedTabsKnown
    self.conversationStore = conversationStore
    self.configStore = configStore
    self.hubRegistry = hubRegistry
    self.adapterResolver = adapterResolver
    self.adapterManager = adapterManager
    self.adapterCoordinator =
      adapterCoordinator ?? HarnessAdapterCoordinator(manager: adapterManager)
    self.usageStore =
      usageStore
      ?? HarnessUsageStore(
        provider: HarnessUsageProviderFactory.make(adapterResolver: adapterResolver))
    self.modelProbeStore =
      modelProbeStore
      ?? HarnessModelProbeStore(
        provider: HarnessModelProbeProviderFactory.make(adapterResolver: adapterResolver))
    self.hookRunner = hookRunner ?? HarnessHookRunner()
    hubRegistry.hookRunner = self.hookRunner
    wireUsageStore()
    wireModelProbeStore()
    wireFallbackPolicy()
  }

  /// 起動するアダプタの変更（導入・更新・削除・カスタムコマンド変更）を、使用量とモデル候補の取得へ伝える。
  func invalidateAdapterConfiguration(for kind: HarnessAgentKind) {
    usageStore.invalidateAdapterConfiguration(for: kind)
    modelProbeStore.invalidateAdapterConfiguration(for: kind)
  }

  /// 3 CLI のアダプタの診断。導入中の CLI は使えるものとして扱う。
  func inspectAdapters(
    settings: EffectiveSettings, path: String? = nil
  ) -> [HarnessAgentKind: HarnessAdapterStatus] {
    adapterResolver.inspectAll(
      settings: settings, installingKinds: adapterCoordinator.installingKinds, path: path)
  }

  /// 起動コマンドの解決口。子の起動や再開のたびに最新の設定で解決する。どの起動元でも解決できない CLI が導入中なら、
  /// 導入の完了を待って解決し直す。待つ側の取消は導入を止めない。
  func makeAdapterLauncher(
    settings: @escaping @MainActor () -> EffectiveSettings
  ) -> HarnessAdapterLauncher {
    { [adapterResolver, adapterCoordinator] kind in
      while true {
        do {
          return try adapterResolver.resolveCommand(for: kind, settings: settings())
        } catch HarnessAdapterError.adapterNotInstalled {
          guard let install = adapterCoordinator.installTask(for: kind) else {
            throw HarnessAdapterError.adapterNotInstalled(kind)
          }
          try await HarnessTaskWait.value(of: install)
        }
      }
    }
  }

  /// 設定 DB・使用量の変更を判定材料の変更として集約し、会話レジストリへ起動判定・手動選択の記録・回復待ちの
  /// 再確認の口を結線する。
  private func wireFallbackPolicy() {
    _ = configStore.addChangeObserver { [weak self] kind in
      switch kind {
      case .fallbackPriorities, .reservedPools, .databaseFault:
        self?.notifyFallbackPolicyChanged(.config(kind))
      case .manualSelection, .trust, .pluginEnablement:
        break
      }
    }
    _ = usageStore.addChangeObserver { [weak self] kind in
      self?.notifyFallbackPolicyChanged(.usage(kind))
    }
    hubRegistry.fallbackLaunchContextProvider = { [weak self] workspaceId in
      self?.fallbackLaunchContext(workspaceId: workspaceId)
    }
    hubRegistry.onManualModelSelection = { [weak configStore] kind, model in
      try? configStore?.recordManualSelection(kind: kind, model: model)
    }
    hubRegistry.recoveryServicesProvider = { [weak self] workspaceId in
      self?.recoveryServices(workspaceId: workspaceId) ?? .standalone
    }
  }

  /// 使用量・モデル候補の取得口が参照するカスタムアダプタコマンド（既定の workspace）を差し替える。
  func setCustomAdapterCommandProvider(
    _ provider: @escaping @MainActor (HarnessAgentKind) -> String?
  ) {
    usageStore.customAdapterCommandProvider = provider
    modelProbeStore.customAdapterCommandProvider = provider
  }

  /// 使用量・モデル候補の両ストアへアダプタ変異中判定を、使用量ストアへライブ接続の貸し出しを、
  /// 会話レジストリへ使用量通知・`agy` 裏取りの受け口を結線する。
  private func wireUsageStore() {
    let hubRegistry = self.hubRegistry
    let usageStore = self.usageStore
    usageStore.liveQuotaConnection = { [weak hubRegistry] kind in
      hubRegistry?.activeQuotaCapableConnection(for: kind)
    }
    let isAdapterMutating: @MainActor (HarnessAgentKind) -> Bool = { [weak self] kind in
      self?.isAdapterMutating(kind) ?? false
    }
    usageStore.isAdapterMutating = isAdapterMutating
    modelProbeStore.isAdapterMutating = isAdapterMutating
    hubRegistry.onUsageSignal = { [weak usageStore] signal in
      usageStore?.handleSignal(signal)
    }
    hubRegistry.agyQuotaVerifier = { [weak usageStore] model in
      await usageStore?.verifyAgyQuotaExhaustion(forModel: model) ?? .inconclusive
    }
  }

  /// アダプタの導入・更新・削除が進行中か（一時プローブの起動を見送る）。
  private func isAdapterMutating(_ kind: HarnessAgentKind) -> Bool {
    adapterManager.isMutating(kind: kind) || adapterCoordinator.isOperationActive(for: kind)
  }

  /// モデル候補ストアへ候補の参照・書き戻し口を、会話レジストリへ候補の更新通知・`ListModels` の応答口・
  /// `Agent` の明示モデルの照合に使う候補の取得口を結線する。
  private func wireModelProbeStore() {
    let hubRegistry = self.hubRegistry
    let modelProbeStore = self.modelProbeStore
    modelProbeStore.liveModelChoice = { [weak hubRegistry] kind in
      hubRegistry?.liveModelChoice(for: kind)
    }
    modelProbeStore.cachedModelChoice = { [weak hubRegistry] kind in
      hubRegistry?.cachedModelChoice(for: kind)
    }
    modelProbeStore.commitModelCache = { [weak hubRegistry] kind, choice, origin in
      hubRegistry?.commitModelCache(kind: kind, choice: choice, origin: origin) ?? .failed
    }
    modelProbeStore.installTask = { [weak adapterCoordinator] kind in
      adapterCoordinator?.installTask(for: kind)
    }
    hubRegistry.onModelCacheUpdated = { [weak modelProbeStore] kind, choice in
      guard !choice.options.isEmpty else { return }
      modelProbeStore?.clearFailure(for: kind)
    }
    hubRegistry.listModelsProvider = { [weak self] input, workspaceId, hub in
      guard let self else { throw HarnessHubError.hubClosed }
      return try await self.listModels(input, workspaceId: workspaceId, currentHub: hub)
    }
    hubRegistry.agentModelOptionsProbe = { [weak self] kind, workspaceId in
      guard let self else { return .failed(HarnessMessages.modelProbeTerminating) }
      let command = self.effectiveSettingsForWorkspace(workspaceId)[
        SettingKeys.harnessAdapterCommand(for: kind)]
      let result = await self.modelProbeStore.fetchModels(
        for: kind, customAdapterCommand: .some(command), force: false)
      if case .failed(let message) = result { return .failed(message) }
      return .available
    }
  }

  static func open(for outcome: WorkspacePersistence.LoadOutcome) -> HarnessRuntime {
    let areSavedTabsKnown: Bool
    let heldIds: Set<String>
    switch outcome {
    case .loaded(let file):
      areSavedTabsKnown = true
      heldIds = Set(
        file.workspaces.flatMap { ws in
          ws.tabs.compactMap { $0.conversationId?.uuidString }
        })
    case .absentOrEmpty:
      areSavedTabsKnown = true
      heldIds = []
    case .unusable:
      areSavedTabsKnown = false
      heldIds = []
    }
    let conversationStore = HarnessConversationStore.open(
      pruneOnOpen: areSavedTabsKnown,
      holding: heldIds,
      onFault: { NSLog("%@", "[harness] conversation store fault: \($0)") }
    )
    let configStore = HarnessConfigStore.open(
      onFault: { NSLog("%@", "[harness] config store fault: \($0)") }
    )
    let hubRegistry = HarnessHubRegistry(store: conversationStore, configStore: configStore)
    let adapterResolver = HarnessAdapterResolver()
    let usageStore = HarnessUsageStore(
      provider: HarnessUsageProviderFactory.make(adapterResolver: adapterResolver))
    let modelProbeStore = HarnessModelProbeStore(
      provider: HarnessModelProbeProviderFactory.make(adapterResolver: adapterResolver))
    let adapterManager = HarnessAdapterManager(
      isKindInUse: { [weak hubRegistry, weak usageStore, weak modelProbeStore] kind in
        (hubRegistry?.isKindInUse(kind) ?? true) || (usageStore?.isKindInUse(kind) ?? true)
          || (modelProbeStore?.isKindInUse(kind) ?? true)
      },
      canMutateAdapters: { [weak conversationStore, weak configStore] in
        (conversationStore?.isAvailable ?? false) && (configStore?.isAvailable ?? false)
      }
    )
    return HarnessRuntime(
      conversationStore: conversationStore,
      configStore: configStore,
      hubRegistry: hubRegistry,
      adapterResolver: adapterResolver,
      adapterManager: adapterManager,
      usageStore: usageStore,
      modelProbeStore: modelProbeStore,
      areSavedTabsKnown: areSavedTabsKnown
    )
  }

  var isTerminating: Bool {
    hubRegistry.isTerminating || adapterCoordinator.isTerminating
  }

  var needsDeferredShutdown: Bool {
    hubRegistry.hasAnyLiveEntries || adapterManager.hasActiveTasks
      || adapterCoordinator.hasPendingWork || usageStore.hasActiveProbes
      || modelProbeStore.hasActiveProbes || hookRunner.hasActiveRuns
  }

  func modelCatalog(
    settings: EffectiveSettings,
    currentHub: HarnessHub? = nil
  ) -> HarnessModelCatalogSnapshot {
    HarnessModelCatalog.snapshot(
      settings: settings,
      adapterResolver: adapterResolver,
      installingKinds: adapterCoordinator.installingKinds,
      hubRegistry: hubRegistry,
      currentHub: currentHub
    )
  }

  /// 会話 DB・設定 DB の両方が使える（`isAvailable`）ときだけ実行する。使えないときは、state ディレクトリの専有
  /// （`StateDirLock`）を持たない相手が DB を持ち、消す世代を使っていることがある。
  @discardableResult
  func pruneUnusedAdaptersOnLaunch() -> Task<Void, Never>? {
    guard !isTerminating, !didStartLaunchPrune,
      conversationStore.isAvailable, configStore.isAvailable
    else { return nil }
    didStartLaunchPrune = true
    let manager = adapterManager
    let task = Task { @MainActor [weak self] in
      await manager.pruneUnusedGenerations()
      self?.adapterPruneTask = nil
    }
    adapterPruneTask = task
    return task
  }

  func cancelLaunchPrune() {
    adapterPruneTask?.cancel()
    adapterPruneTask = nil
  }

  func markTerminating() {
    cancelLaunchPrune()
    hubRegistry.markTerminating()
    adapterCoordinator.cancelAll()
    usageStore.markTerminating()
    modelProbeStore.markTerminating()
    hookRunner.markTerminating()
  }

  @discardableResult
  func beginShutdownAll() -> Task<Void, Never> {
    markTerminating()
    let hubTask = hubRegistry.beginShutdownAll()
    let coordinator = adapterCoordinator
    let usageStore = self.usageStore
    let modelProbeStore = self.modelProbeStore
    let hookRunner = self.hookRunner
    return Task { @MainActor in
      await withTaskGroup(of: Void.self) { group in
        group.addTask { await hubTask.value }
        group.addTask { @MainActor in await coordinator.cancelAllAndWait() }
        group.addTask { @MainActor in await usageStore.cancelAllAndWait() }
        group.addTask { @MainActor in await modelProbeStore.cancelAllAndWait() }
        group.addTask { @MainActor in await hookRunner.cancelAllAndWait() }
      }
    }
  }

  func finalizeForTermination() {
    markTerminating()
    fallbackRecoveryScheduler.cancel()
    hubRegistry.forceImmediateShutdownForExit()
    usageStore.forceImmediateShutdownForExit()
    modelProbeStore.forceImmediateShutdownForExit()
    conversationStore.close()
    configStore.close()
  }
}

extension HarnessRuntime {
  /// `ListModels` の応答。対象 CLI のモデル候補（`refresh` なら全件、そうでなければ未取得の CLI だけ）と
  /// 利用枠（`refresh` なら強制、そうでなければ期限切れのみ）を並行して取り直してから組み立てる。
  /// CLI ごとの取得失敗は全体を落とさず、その CLI の `fetchError` に収める。
  func listModels(
    _ input: HarnessListModelsInput,
    workspaceId: UUID,
    currentHub: HarnessHub?
  ) async throws -> String {
    let settings = effectiveSettingsForWorkspace(workspaceId)
    let targets = input.cli.map { [$0] } ?? HarnessAgentKind.allCases
    let before = modelCatalog(settings: settings, currentHub: currentHub)
    let availableTargets = targets.filter { before.entry(for: $0).isAdapterAvailable }
    let probeKinds = availableTargets.filter {
      input.refresh || before.entry(for: $0).optionSource == .none
    }
    let commands = Dictionary(
      uniqueKeysWithValues: availableTargets.map {
        ($0, settings[SettingKeys.harnessAdapterCommand(for: $0)])
      })
    let usageTask =
      input.refresh
      ? usageStore.refresh(kinds: availableTargets, force: true, customAdapterCommands: commands)
      : usageStore.refreshIfStale(kinds: availableTargets, customAdapterCommands: commands)
    let modelProbeStore = self.modelProbeStore
    var fetchErrors: [HarnessAgentKind: String] = [:]
    await withTaskGroup(of: (HarnessAgentKind, String?).self) { group in
      for kind in probeKinds {
        let command = commands[kind] ?? nil
        group.addTask { @MainActor in
          let result = await modelProbeStore.fetchModels(
            for: kind, customAdapterCommand: .some(command), force: input.refresh)
          if case .failed(let message) = result { return (kind, message) }
          return (kind, nil)
        }
      }
      for await (kind, message) in group {
        if let message { fetchErrors[kind] = message }
      }
    }
    if let usageTask { _ = try? await HarnessTaskWait.value(of: usageTask) }
    try Task.checkCancellation()
    let catalog = modelCatalog(settings: settings, currentHub: currentHub)
    let report = HarnessListModelsReport(
      targets: targets,
      catalog: catalog,
      fetchErrors: fetchErrors,
      policy: fallbackPolicyContext(settings: settings, adapterStatuses: catalog.adapterStatuses))
    return try report.encodedJSON()
  }
}
