import Foundation

extension HarnessRuntime {
  /// 切替条件（しきい値・従量課金枠）の設定変更を伝える。
  func notifyFallbackSettingsChanged() {
    notifyFallbackPolicyChanged(.settings)
  }

  /// 判定材料の変更の単一集約口。UI の購読リビジョンを進め、`WindowController` へ伝える。
  func notifyFallbackPolicyChanged(_ reason: HarnessFallbackPolicyChangeReason) {
    policySignals.bump()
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
      reservedPools: configStore.isAvailable ? configStore.reservedPools : [],
      quotasByKind: usageStore.quotasByKind,
      adapterStatuses: adapterStatuses,
      now: usageStore.now())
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
