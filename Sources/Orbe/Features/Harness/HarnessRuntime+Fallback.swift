import Foundation

extension HarnessRuntime {
  /// 切替条件（しきい値・従量課金枠）の設定変更を伝える。
  func notifyFallbackSettingsChanged() {
    notifyFallbackPolicyChanged(.settings)
  }

  /// 判定材料の変更の単一集約口。UI の購読リビジョンを進め、稼働中の会話（回復待ちの再判定）と
  /// `WindowController` へ伝える。
  func notifyFallbackPolicyChanged(_ reason: HarnessFallbackPolicyChangeReason) {
    policySignals.bump()
    hubRegistry.broadcastFallbackPolicyChange(reason)
    onFallbackPolicyChanged?(reason)
  }

  /// 実効設定とアダプタ診断から、現時点のフォールバック判定の文脈を組み立てる（I/O なし）。
  func fallbackPolicyContext(
    settings: EffectiveSettings,
    adapterStatuses: [HarnessAgentKind: HarnessAdapterStatus]
  ) -> HarnessFallbackPolicyContext {
    HarnessFallbackPolicyContext(
      threshold: settings.harnessFallbackThreshold,
      overagePolicy: settings.harnessFallbackOverage,
      reservedPools: configStore.reservedPools,
      quotasByKind: usageStore.quotasByKind,
      adapterStatuses: adapterStatuses,
      now: usageStore.now())
  }

  /// 回復待ちの再確認の口。利用枠は会話が属する workspace のカスタムアダプタコマンドで取り直す。
  func recoveryServices(workspaceId: UUID) -> HarnessRecoveryServices {
    var services = HarnessRecoveryServices.standalone
    services.refreshUsage = { [weak self] kinds in
      guard let self else { return [] }
      let settings = self.effectiveSettingsForWorkspace(workspaceId)
      let commands = Dictionary(
        uniqueKeysWithValues: kinds.map {
          ($0, settings[SettingKeys.harnessAdapterCommand(for: $0)])
        })
      return await self.usageStore.refreshForRecovery(kinds: kinds, customAdapterCommands: commands)
    }
    services.hasLiveQuotaConnection = { [weak usageStore] kind in
      guard let usageStore else { return false }
      return usageStore.liveQuotaConnection(kind) != nil
        && usageStore.quota(for: kind).state == .loaded
    }
    return services
  }

  /// 呼び出し元 workspace の実効設定でアダプタを診断し、役割あり子の起動判定の材料を組み立てる。
  func fallbackLaunchContext(workspaceId: UUID) -> HarnessFallbackLaunchContext {
    let settings = effectiveSettingsForWorkspace(workspaceId)
    let statuses = adapterResolver.inspectAll(settings: settings)
    return HarnessFallbackLaunchContext(
      config: configStore.snapshot(),
      workspaceId: workspaceId,
      policy: fallbackPolicyContext(settings: settings, adapterStatuses: statuses))
  }
}
