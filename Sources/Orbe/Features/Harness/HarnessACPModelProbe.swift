import Darwin
import Foundation

/// 未接続の CLI からモデル候補を取得する本番プロバイダ。`claude` / `codex` は会話を残さない
/// `session/options`、`session/options` を持たない `agy` は `agy models` の一覧を使う。
final class HarnessStandaloneModelProbeProvider: HarnessModelProbeProvider, @unchecked Sendable {
  static let defaultTimeout: TimeInterval = 15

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

  func fetchModels(
    for kind: HarnessAgentKind,
    customAdapterCommand: String?
  ) async -> HarnessModelProbeOutcome {
    switch kind {
    case .claude, .codex:
      await probeSessionOptions(kind: kind, customAdapterCommand: customAdapterCommand)
    case .agy:
      await runAgyModels()
    }
  }

  func signalImmediateStopAll() {
    stoppers.stopAll()
  }

  // MARK: - claude / codex（`initialize` → `session/options`）

  private func probeSessionOptions(
    kind: HarnessAgentKind,
    customAdapterCommand: String?
  ) async -> HarnessModelProbeOutcome {
    let resolver = adapterResolver
    let pathProvider = self.pathProvider
    let resolved = await Task.detached { () -> Result<HarnessAdapterCommand, Error> in
      Result {
        try resolver.resolveCommand(
          for: kind, customCommand: customAdapterCommand, path: pathProvider())
      }
    }.value
    let command: HarnessAdapterCommand
    switch resolved {
    case .success(let value):
      command = value
    case .failure(let error):
      return .unavailable(
        (error as? LocalizedError)?.errorDescription ?? HarnessMessages.modelProbeUnavailable)
    }
    guard !Task.isCancelled else { return .failed(HarnessMessages.modelProbeTimedOut) }
    let cwd = FileManager.default.temporaryDirectory.path
    let result = await HarnessACPProbeExchange.run(
      command: command, label: "dev.orbe.harness.models.\(kind.rawValue)", timeout: timeout,
      stoppers: stoppers
    ) { exchange in
      await Self.exchangeSessionOptions(exchange, cwd: cwd)
    }
    switch result {
    case .success(let outcome): return outcome
    case .failure(.executableNotFound): return .unavailable(HarnessMessages.modelProbeUnavailable)
    case .failure(.launchFailed): return .failed(HarnessMessages.modelProbeLaunchFailed)
    case .failure(.timedOut): return .failed(HarnessMessages.modelProbeTimedOut)
    }
  }

  private static func exchangeSessionOptions(
    _ exchange: HarnessACPProbeExchange,
    cwd: String
  ) async -> HarnessModelProbeOutcome {
    switch await exchange.initialize() {
    case .failed:
      return .failed(HarnessMessages.modelProbeInvalidResponse)
    case .unsupportedVersion:
      return .unavailable(HarnessMessages.modelProbeUnsupported)
    case .accepted(let capabilities):
      guard capabilities["sessionCapabilities"]?["options"]?.objectValue != nil else {
        return .unavailable(HarnessMessages.modelProbeUnsupported)
      }
    }
    switch await exchange.request(id: 2, method: "session/options", params: ["cwd": .string(cwd)])
    {
    case .result(let value):
      let options = HarnessACPDecode.configOptions(value["configOptions"]?.arrayValue ?? [])
      guard let model = options.first(where: { $0.category == "model" }),
        !model.options.isEmpty
      else { return .failed(HarnessMessages.modelProbeInvalidResponse) }
      return .fetched(
        choice: HarnessModelChoice(
          configId: model.id, currentValue: model.currentValue, options: model.options),
        origin: .acp)
    case .error(let code):
      return HarnessACPProbeExchange.unavailableErrorCodes.contains(code)
        ? .unavailable(HarnessMessages.modelProbeUnsupported)
        : .failed(HarnessMessages.modelProbeInvalidResponse)
    case .exited:
      return .failed(HarnessMessages.modelProbeExited)
    }
  }

  // MARK: - agy（`agy models` のワンショット実行）

  private func runAgyModels() async -> HarnessModelProbeOutcome {
    let run = await HarnessAgyCommand.run(
      arguments: ["models"], baseEnvironment: adapterResolver.baseEnvironment,
      pathProvider: pathProvider, timeout: timeout, stoppers: stoppers)
    switch run {
    case .notFound:
      return .unavailable(HarnessMessages.modelProbeUnavailable)
    case .cancelled:
      return .failed(HarnessMessages.modelProbeTimedOut)
    case .finished(let outcome):
      return Self.classifyAgyModels(outcome)
    }
  }

  static func classifyAgyModels(_ outcome: BackgroundProcess.Outcome) -> HarnessModelProbeOutcome {
    switch outcome.ending {
    case .exited(0):
      guard let options = HarnessAgyModelsParse.parse(outcome.stdout.data), !options.isEmpty else {
        return .failed(HarnessMessages.modelProbeInvalidResponse)
      }
      return .fetched(
        choice: HarnessModelChoice(configId: "model", currentValue: "", options: options),
        origin: .cliModels)
    case .exited:
      return .failed(HarnessMessages.modelProbeExited)
    case .launchFailed(let code):
      return code == ENOENT
        ? .unavailable(HarnessMessages.modelProbeUnavailable)
        : .failed(HarnessMessages.modelProbeLaunchFailed)
    case .limited:
      return .failed(HarnessMessages.modelProbeTimedOut)
    case .stopped, .signaled:
      return .failed(HarnessMessages.modelProbeExited)
    }
  }
}

/// `agy models` の 2 列 TSV（モデル ID・表示名）を、ACP 接続が使うファミリ ID へ正規化する。
/// effort 接尾辞（`-high` 等）だけを取り除き、未知の接尾辞はそのまま残す。
enum HarnessAgyModelsParse {
  private static let effortSuffixes = ["minimal", "low", "medium", "high", "xhigh", "max"]

  static func parse(_ data: Data) -> [HarnessACPSelectOption]? {
    guard let text = String(data: data, encoding: .utf8) else { return nil }
    var seen: Set<String> = []
    var result: [HarnessACPSelectOption] = []
    for rawLine in text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
      guard let tab = rawLine.firstIndex(of: "\t") else { continue }
      let rawId = rawLine[..<tab].trimmingCharacters(in: .whitespaces)
      let rawName = rawLine[rawLine.index(after: tab)...].trimmingCharacters(in: .whitespaces)
      guard !rawId.isEmpty else { continue }
      let (id, name) = normalize(id: rawId, name: rawName)
      guard HarnessCatalogIdentifier.isValidModelName(id), seen.insert(id).inserted else {
        continue
      }
      result.append(HarnessACPSelectOption(value: id, name: name.isEmpty ? id : name))
    }
    return result
  }

  private static func normalize(id: String, name: String) -> (String, String) {
    let lowered = id.lowercased()
    for effort in effortSuffixes {
      let suffix = "-\(effort)"
      guard lowered.hasSuffix(suffix) else { continue }
      let base = String(id.dropLast(suffix.count))
      guard !base.isEmpty, HarnessCatalogIdentifier.isValidModelName(base) else { break }
      let nameSuffix = " (\(effort))"
      let trimmedName =
        name.lowercased().hasSuffix(nameSuffix) ? String(name.dropLast(nameSuffix.count)) : name
      return (base, trimmedName)
    }
    return (id, name)
  }
}
