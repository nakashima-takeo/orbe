import Foundation

protocol HarnessUsageProvider: Sendable {
  func fetchStandaloneQuota(
    for kind: HarnessAgentKind,
    customAdapterCommand: String?
  ) async -> HarnessUsageFetchOutcome

  func signalImmediateStopAll()
}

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

struct BlockedHarnessUsageProvider: HarnessUsageProvider {
  func fetchStandaloneQuota(
    for kind: HarnessAgentKind,
    customAdapterCommand: String?
  ) async -> HarnessUsageFetchOutcome { .unavailable }

  func signalImmediateStopAll() {}
}
