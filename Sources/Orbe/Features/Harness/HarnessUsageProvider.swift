import Foundation

/// 未接続時のプラン使用量取得口。
protocol HarnessUsageProvider: Sendable {
  func fetchStandaloneQuota(
    for kind: HarnessAgentKind,
    customAdapterCommand: String?
  ) async -> HarnessUsageFetchOutcome

  /// 起動中の全プローブへ同期で停止を要求する（アプリ終了の安全網）。
  func signalImmediateStopAll()
}

/// テスト隔離用のプラン使用量プロバイダ生成点。
enum HarnessUsageProviderFactory {
  nonisolated(unsafe) static var makeOverride: (() -> any HarnessUsageProvider)?

  static func make(
    adapterResolver: HarnessAdapterResolver,
    pathProvider: @escaping @Sendable () -> String = { ShellPATH.shared.value(wait: .settled) },
    timeout: TimeInterval = HarnessUsageStore.Configuration.default.standaloneProbeTimeout
  ) -> any HarnessUsageProvider {
    makeOverride?()
      ?? HarnessStandaloneUsageProvider(
        adapterResolver: adapterResolver,
        pathProvider: pathProvider,
        timeout: timeout
      )
  }
}

/// テスト環境で外部 CLI の起動を遮断するプロバイダ。
struct BlockedHarnessUsageProvider: HarnessUsageProvider {
  func fetchStandaloneQuota(
    for kind: HarnessAgentKind,
    customAdapterCommand: String?
  ) async -> HarnessUsageFetchOutcome { .unavailable }

  func signalImmediateStopAll() {}
}
