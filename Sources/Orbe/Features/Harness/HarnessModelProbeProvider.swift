import Foundation

enum HarnessModelCacheOrigin: Equatable, Sendable {
  case acp
  case cliModels
}

enum HarnessModelCacheCommitResult: Equatable, Sendable {
  case saved
  case preservedAuthoritative
  case failed
}

enum HarnessModelProbeOutcome: Equatable, Sendable {
  case fetched(
    choice: HarnessModelChoice, origin: HarnessModelCacheOrigin,
    efforts: [String: HarnessEffortCandidates] = [:])
  case unavailable(String)
  case failed(String)
}

protocol HarnessModelProbeProvider: Sendable {
  func fetchModels(from source: HarnessProbeSource) async -> HarnessModelProbeOutcome

  func fetchCLIEffort(
    _ query: HarnessCLIEffortQuery,
    customAdapterCommand: String?,
    canLaunch: @MainActor @Sendable () -> Bool
  ) async -> String?

  func signalImmediateStopAll()
}

enum HarnessModelProbeProviderFactory {
  nonisolated(unsafe) static var makeOverride: (() -> any HarnessModelProbeProvider)?

  static func make(
    adapterResolver: HarnessAdapterResolver,
    pathProvider: @escaping @Sendable () -> String = { ShellPATH.shared.value(wait: .settled) },
    timeout: TimeInterval = HarnessStandaloneModelProbeProvider.defaultTimeout
  ) -> any HarnessModelProbeProvider {
    makeOverride?()
      ?? HarnessStandaloneModelProbeProvider(
        adapterResolver: adapterResolver,
        pathProvider: pathProvider,
        timeout: timeout
      )
  }
}

struct BlockedHarnessModelProbeProvider: HarnessModelProbeProvider {
  func fetchModels(from source: HarnessProbeSource) async -> HarnessModelProbeOutcome {
    .unavailable("テスト環境では外部 CLI の起動を遮断しています。")
  }

  func fetchCLIEffort(
    _ query: HarnessCLIEffortQuery,
    customAdapterCommand: String?,
    canLaunch: @MainActor @Sendable () -> Bool
  ) async -> String? {
    nil
  }

  func signalImmediateStopAll() {}
}
