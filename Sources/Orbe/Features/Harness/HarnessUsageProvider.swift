import Foundation

struct HarnessAgyUsageCommand: Sendable {
  static let arguments = ["usage", "--json"]

  let customAdapterCommand: String?
  let adapterCommand: HarnessAdapterCommand
  let command: HarnessAdapterCommand
}

extension HarnessAgyUsageCommand {
  init?(adapterCommand: HarnessAdapterCommand) {
    guard let usage = adapterCommand.agyUsage else { return nil }
    self.init(
      customAdapterCommand: usage.customAdapterCommand, adapterCommand: adapterCommand,
      command: HarnessAdapterCommand(
        executable: adapterCommand.executable, arguments: usage.arguments,
        environment: adapterCommand.environment,
        resolvesExecutableByPATH: adapterCommand.resolvesExecutableByPATH))
  }
}

struct HarnessStandaloneQuotaResponse: Sendable {
  let outcome: HarnessUsageFetchOutcome
  let adapterCommand: HarnessAdapterCommand?
}

protocol HarnessUsageProvider: Sendable {
  func fetchStandaloneQuota(
    for kind: HarnessAgentKind,
    customAdapterCommand: String?
  ) async -> HarnessStandaloneQuotaResponse

  func fetchAgyQuota(_ usage: HarnessAgyUsageCommand) async -> HarnessUsageFetchOutcome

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
  ) async -> HarnessStandaloneQuotaResponse {
    .init(outcome: .unavailable, adapterCommand: nil)
  }

  func fetchAgyQuota(_ usage: HarnessAgyUsageCommand) async -> HarnessUsageFetchOutcome {
    .unavailable
  }

  func signalImmediateStopAll() {}
}
