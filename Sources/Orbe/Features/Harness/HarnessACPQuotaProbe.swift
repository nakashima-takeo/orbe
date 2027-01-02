import Darwin
import Foundation

final class HarnessStandaloneUsageProvider: HarnessUsageProvider, @unchecked Sendable {
  private let adapterResolver: HarnessAdapterResolver
  private let pathProvider: @Sendable () -> String
  private let timeout: TimeInterval
  private let stoppers = HarnessProbeStoppers()

  init(
    adapterResolver: HarnessAdapterResolver,
    pathProvider: @escaping @Sendable () -> String,
    timeout: TimeInterval
  ) {
    self.adapterResolver = adapterResolver
    self.pathProvider = pathProvider
    self.timeout = timeout
  }

  func fetchStandaloneQuota(
    for kind: HarnessAgentKind,
    customAdapterCommand: String?
  ) async -> HarnessStandaloneQuotaResponse {
    switch kind {
    case .claude: .init(outcome: .unavailable, adapterCommand: nil)
    case .codex:
      .init(
        outcome: await probeCodex(customAdapterCommand: customAdapterCommand), adapterCommand: nil)
    case .agy: await runAgyUsage(customAdapterCommand: customAdapterCommand)
    }
  }

  func signalImmediateStopAll() {
    stoppers.stopAll()
  }

  private func probeCodex(customAdapterCommand: String?) async -> HarnessUsageFetchOutcome {
    let resolver = adapterResolver
    let pathProvider = self.pathProvider
    let command = await Task.detached { () -> HarnessAdapterCommand? in
      try? resolver.resolveCommand(
        for: .codex, customCommand: customAdapterCommand, path: pathProvider())
    }.value
    guard let command else { return .unavailable }
    guard !Task.isCancelled else { return .failed }
    let result = await HarnessACPProbeExchange.run(
      command: command, label: "dev.orbe.harness.usage.codex", timeout: timeout,
      stoppers: stoppers
    ) { exchange in
      await Self.exchangeQuotaStatus(exchange)
    }
    switch result {
    case .success(let outcome): return outcome
    case .failure(.executableNotFound): return .unavailable
    case .failure(.launchFailed), .failure(.timedOut): return .failed
    }
  }

  private static func exchangeQuotaStatus(
    _ exchange: HarnessACPProbeExchange
  ) async -> HarnessUsageFetchOutcome {
    switch await exchange.initialize() {
    case .failed:
      return .failed
    case .unsupportedVersion:
      return .unavailable
    case .accepted(let capabilities):
      guard capabilities["quota"]?.objectValue != nil else { return .unavailable }
    }
    switch await exchange.request(method: "quota/status", params: [:]) {
    case .result(let value):
      guard let status = HarnessACPDecode.quotaStatus(value) else { return .failed }
      let result = HarnessQuotaNormalizationResult(acpStatus: status, kind: .codex)
      return result.hasQuota ? .loaded(pools: result.pools, overage: result.overage) : .unavailable
    case .error(let code):
      return HarnessACPProbeExchange.unavailableErrorCodes.contains(code) ? .unavailable : .failed
    case .exited:
      return .failed
    }
  }

  private func runAgyUsage(customAdapterCommand: String?) async -> HarnessStandaloneQuotaResponse {
    let adapterCommand = await Task.detached { [adapterResolver, pathProvider] in
      try? adapterResolver.resolveCommand(
        for: .agy, customCommand: customAdapterCommand, path: pathProvider())
    }.value
    guard let adapterCommand else {
      return .init(outcome: .unavailable, adapterCommand: nil)
    }
    guard let usage = HarnessAgyUsageCommand(adapterCommand: adapterCommand) else {
      return .init(outcome: .notQueried, adapterCommand: adapterCommand)
    }
    return .init(outcome: await fetchAgyQuota(usage), adapterCommand: adapterCommand)
  }

  func fetchAgyQuota(_ usage: HarnessAgyUsageCommand) async -> HarnessUsageFetchOutcome {
    guard usage.adapterCommand.agyLaunch?.executable?.isCurrent == true else { return .failed }
    switch await HarnessAgyCommand.run(command: usage.command, timeout: timeout, stoppers: stoppers)
    {
    case .cancelled: return .failed
    case .finished(let outcome): return Self.classifyAgyOutcome(outcome)
    }
  }

  static func classifyAgyOutcome(_ outcome: BackgroundProcess.Outcome) -> HarnessUsageFetchOutcome {
    switch outcome.ending {
    case .exited(0):
      switch HarnessAgyUsageParse.parse(outcome.stdout.data) {
      case .pools(let pools):
        return pools.isEmpty ? .unavailable : .loaded(pools: pools, overage: nil)
      case .unavailable: return .unavailable
      case .malformed: return .failed
      }
    case .exited:
      return HarnessAgyUsageParse.parse(outcome.stdout.data) == .unavailable
        ? .unavailable : .failed
    case .launchFailed(let code):
      return code == ENOENT ? .unavailable : .failed
    case .stopped, .limited, .signaled:
      return .failed
    }
  }
}
