import Darwin
import Foundation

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

  func fetchModels(from source: HarnessProbeSource) async -> HarnessModelProbeOutcome {
    switch source.kind {
    case .claude, .codex:
      await probeSessionOptions(
        kind: source.kind, customAdapterCommand: source.customAdapterCommand)
    case .agy:
      await runAgyModels(source.agyModels)
    }
  }

  func fetchCLIEffort(
    _ query: HarnessCLIEffortQuery,
    customAdapterCommand: String?,
    canLaunch: @MainActor @Sendable () -> Bool
  ) async -> String? {
    guard let params = query.params,
      case .success(let command) = await resolveCommand(
        for: query.kind, customAdapterCommand: customAdapterCommand),
      await canLaunch(), !Task.isCancelled
    else { return nil }
    let result = await HarnessACPProbeExchange.run(
      command: command, cwd: query.cwd, label: "dev.orbe.harness.effort.\(query.kind.rawValue)",
      timeout: timeout, stoppers: stoppers
    ) { exchange -> String? in
      guard case .accepted = await exchange.initialize(),
        case .result(let response) = await exchange.request(
          method: HarnessCLIEffortQuery.method, params: params)
      else { return nil }
      return query.value(in: response)
    }
    return try? result.get()
  }

  func signalImmediateStopAll() {
    stoppers.stopAll()
  }

  private func resolveCommand(
    for kind: HarnessAgentKind, customAdapterCommand: String?
  ) async -> Result<HarnessAdapterCommand, Error> {
    let resolver = adapterResolver
    let pathProvider = self.pathProvider
    return await Task.detached {
      Result {
        try resolver.resolveCommand(
          for: kind, customCommand: customAdapterCommand, path: pathProvider())
      }
    }.value
  }

  private func probeSessionOptions(
    kind: HarnessAgentKind,
    customAdapterCommand: String?
  ) async -> HarnessModelProbeOutcome {
    let command: HarnessAdapterCommand
    switch await resolveCommand(for: kind, customAdapterCommand: customAdapterCommand) {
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
    switch await exchange.initialize(requestsModelEfforts: true) {
    case .failed:
      return .failed(HarnessMessages.modelProbeInvalidResponse)
    case .unsupportedVersion:
      return .unavailable(HarnessMessages.modelProbeUnsupported)
    case .accepted(let capabilities):
      guard capabilities["sessionCapabilities"]?["options"]?.objectValue != nil else {
        return .unavailable(HarnessMessages.modelProbeUnsupported)
      }
    }
    switch await exchange.request(method: "session/options", params: ["cwd": .string(cwd)])
    {
    case .result(let value):
      let rawOptions = value["configOptions"]?.arrayValue ?? []
      let options = HarnessACPDecode.configOptions(rawOptions)
      guard let model = options.first(where: { $0.category == "model" }),
        !model.options.isEmpty
      else { return .failed(HarnessMessages.modelProbeInvalidResponse) }
      return .fetched(
        choice: HarnessModelChoice(
          configId: model.id, currentValue: model.currentValue, options: model.options),
        origin: .acp, efforts: HarnessACPDecode.modelEfforts(rawOptions))
    case .error(let code):
      return HarnessACPProbeExchange.unavailableErrorCodes.contains(code)
        ? .unavailable(HarnessMessages.modelProbeUnsupported)
        : .failed(HarnessMessages.modelProbeInvalidResponse)
    case .exited:
      return .failed(HarnessMessages.modelProbeExited)
    }
  }

  private func runAgyModels(
    _ resolution: AgySubcommandResolution?
  ) async -> HarnessModelProbeOutcome {
    let command: HarnessAdapterCommand
    switch resolution {
    case .command(let resolved):
      command = resolved
    case .unsupportedCustomCommand:
      return .unavailable(L10n.string(.harnessModelProbeUnknownTarget, .ja))
    case .failed(let error):
      return .unavailable(error.errorDescription ?? HarnessMessages.modelProbeUnavailable)
    case nil:
      return .unavailable(HarnessMessages.modelProbeUnavailable)
    }
    guard command.agyLaunch?.executable?.isCurrent == true else {
      return .failed(HarnessMessages.modelProbeExited)
    }
    switch await HarnessAgyCommand.run(command: command, timeout: timeout, stoppers: stoppers) {
    case .cancelled:
      return .failed(HarnessMessages.modelProbeTimedOut)
    case .finished(let outcome):
      return Self.classifyAgyModels(outcome)
    }
  }

  static func classifyAgyModels(_ outcome: BackgroundProcess.Outcome) -> HarnessModelProbeOutcome {
    switch outcome.ending {
    case .exited(0):
      guard let parsed = HarnessAgyModelsParse.parse(outcome.stdout.data), !parsed.options.isEmpty
      else { return .failed(HarnessMessages.modelProbeInvalidResponse) }
      return .fetched(
        choice: HarnessModelChoice(configId: "model", currentValue: "", options: parsed.options),
        origin: .cliModels, efforts: parsed.efforts)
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

extension HarnessAdapterStatus {
  var answersModelProbe: Bool {
    guard kind == .agy else { return isAvailable }
    return switch resolution {
    case .launchable(.shellPATH), .launchable(.managed), .installing: true
    case .launchable(.custom(_, let answers)): answers
    case .failed: false
    }
  }
}

enum HarnessAgyModelsParse {
  struct Listing: Equatable {
    let options: [HarnessACPSelectOption]
    let efforts: [String: HarnessEffortCandidates]
  }

  private static let effortSuffixes = ["none", "low", "medium", "high", "xhigh", "max"]

  static func parse(_ data: Data) -> Listing? {
    guard let text = String(data: data, encoding: .utf8) else { return nil }
    var options: [HarnessACPSelectOption] = []
    var suffixes: [String: Set<String>] = [:]
    for rawLine in text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
      guard let tab = rawLine.firstIndex(of: "\t") else { continue }
      let rawId = rawLine[..<tab].trimmingCharacters(in: .whitespaces)
      let rawName = rawLine[rawLine.index(after: tab)...].trimmingCharacters(in: .whitespaces)
      guard !rawId.isEmpty else { continue }
      let (option, effort) = normalize(id: rawId, name: rawName)
      guard HarnessIdentifier.isValidModelName(option.value) else { continue }
      if suffixes[option.value] == nil {
        suffixes[option.value] = []
        options.append(option)
      }
      if let effort { suffixes[option.value]?.insert(effort) }
    }
    return Listing(
      options: options,
      efforts: suffixes.mapValues { found in
        HarnessEffortCandidates(
          options: effortSuffixes.filter(found.contains).map {
            HarnessEffortOption(value: $0, detail: nil)
          },
          recommended: nil)
      })
  }

  private static func normalize(
    id: String, name: String
  ) -> (option: HarnessACPSelectOption, effort: String?) {
    let lowered = id.lowercased()
    for effort in effortSuffixes {
      let suffix = "-\(effort)"
      guard lowered.hasSuffix(suffix) else { continue }
      let base = String(id.dropLast(suffix.count))
      guard !base.isEmpty, HarnessIdentifier.isValidModelName(base) else { break }
      let nameSuffix = " (\(effort))"
      let trimmedName =
        name.lowercased().hasSuffix(nameSuffix) ? String(name.dropLast(nameSuffix.count)) : name
      return (makeOption(base, name: trimmedName), effort)
    }
    return (makeOption(id, name: name), nil)
  }

  private static func makeOption(_ value: String, name: String) -> HarnessACPSelectOption {
    HarnessACPSelectOption(value: value, name: name.isEmpty ? value : name)
  }
}
