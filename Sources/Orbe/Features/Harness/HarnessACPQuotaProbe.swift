import Darwin
import Foundation

/// 未接続時のプラン使用量取得（`codex-acp` のセッション無し `quota/status`、`agy usage --json`）を担う本番プロバイダ。
/// `claude` は裏で仮セッションを開かないため常に `.unavailable` を返す。
/// 起動中のプローブは同期停止ハンドラ台帳に載り、`signalImmediateStopAll()` で一括停止できる。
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
  ) async -> HarnessUsageFetchOutcome {
    switch kind {
    case .claude: .unavailable
    case .codex: await probeCodex(customAdapterCommand: customAdapterCommand)
    case .agy: await runAgyUsage()
    }
  }

  func signalImmediateStopAll() {
    stoppers.stopAll()
  }

  // MARK: - codex（セッション無しの `quota/status`）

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
    switch await exchange.request(id: 2, method: "quota/status", params: [:]) {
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

  // MARK: - agy（`agy usage --json` のワンショット実行）

  private func runAgyUsage() async -> HarnessUsageFetchOutcome {
    let run = await HarnessAgyCommand.run(
      arguments: ["usage", "--json"], baseEnvironment: adapterResolver.baseEnvironment,
      pathProvider: pathProvider, timeout: timeout, stoppers: stoppers)
    switch run {
    case .notFound: return .unavailable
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
