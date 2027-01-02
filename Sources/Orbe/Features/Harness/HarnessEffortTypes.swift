struct HarnessEffortOption: Codable, Equatable, Sendable {
  let value: String
  let detail: String?
}

extension [HarnessEffortOption] {
  func option(_ value: String) -> HarnessEffortOption? {
    first { $0.value == value }
  }

  func fillingDetails(from other: Self) -> Self {
    map {
      HarnessEffortOption(value: $0.value, detail: $0.detail ?? other.option($0.value)?.detail)
    }
  }

}

struct HarnessEffortCandidates: Equatable, Sendable {
  let options: [HarnessEffortOption]
  let recommended: String?
  let isFetched: Bool

  init(options: [HarnessEffortOption], recommended: String?, isFetched: Bool = false) {
    self.options = options
    self.isFetched = isFetched
    self.recommended = recommended.flatMap { options.option($0)?.value }
  }

  var fetchedOptions: [HarnessEffortOption]? { isFetched ? options : nil }
}

struct HarnessReportedEffort: Equatable, Sendable {
  let configId: String
  let value: String
  let options: [HarnessEffortOption]

  init?(_ configOptions: [HarnessACPConfigOption]) {
    guard let option = configOptions.first(where: { $0.category == "thought_level" }) else {
      return nil
    }
    let options = option.options.filter { HarnessIdentifier.isValidModelName($0.value) }
    guard !options.isEmpty, HarnessIdentifier.isValidModelName(option.currentValue) else {
      return nil
    }
    configId = option.id
    value = option.currentValue
    self.options = options.map {
      HarnessEffortOption(
        value: $0.value, detail: HarnessTextSanitizer.sanitizeOptionalTitle($0.description))
    }
  }

  func selectableOptions(for kind: HarnessAgentKind) -> [HarnessEffortOption] {
    options.filter { kind.isSelectableEffort($0.value) }
  }
}

extension HarnessAgentKind {
  func isSelectableEffort(_ value: String) -> Bool {
    self != .claude || value != "default"
  }
}

struct HarnessEffortChoice: Equatable, Sendable {
  let kind: HarnessAgentKind
  let model: String
  let effort: String
  var isRequired = false

  func unavailability(in options: [HarnessEffortOption]?) -> HarnessUnavailableEffort? {
    let isMissing = options.map { $0.option(effort) == nil } ?? false
    guard isMissing || !kind.isSelectableEffort(effort) else { return nil }
    return HarnessUnavailableEffort(
      kind: kind, model: model, effort: effort, selectable: options?.map(\.value))
  }

  func launchCheck(
    candidates: HarnessEffortCandidates?,
    adapterStatuses: [HarnessAgentKind: HarnessAdapterStatus]?,
    probe: HarnessModelProbeResult?
  ) -> HarnessEffortLaunchCheck {
    let answersProbe = adapterStatuses.map { $0[kind]?.answersModelProbe == true } ?? true
    let hasValidProbe = probe != nil && probe != .invalidated
    let options =
      hasValidProbe ? probe?.efforts?[model]?.fetchedOptions : candidates?.fetchedOptions
    if probe == .invalidated, answersProbe, options == nil, kind.isSelectableEffort(effort) {
      return .needsProbe
    }
    guard let unavailable = unavailability(in: answersProbe ? options : nil) else { return .usable }
    if !hasValidProbe, kind.isSelectableEffort(effort) { return .needsProbe }
    return .unavailable(unavailable)
  }
}

enum HarnessEffortLaunchCheck: Equatable, Sendable {
  case usable
  case needsProbe
  case unavailable(HarnessUnavailableEffort)
}

struct HarnessUnavailableEffort: Equatable, Sendable {
  let kind: HarnessAgentKind
  let model: String
  let effort: String
  let selectable: [String]?
}

enum HarnessEffortObservation: Equatable, Sendable {
  case opened(
    source: HarnessProbeSource, effort: String?, validity: HarnessCacheValidityScope = .all)
  case reported(
    kind: HarnessAgentKind, model: String, effort: HarnessReportedEffort?,
    connectedAt: ContinuousClock.Instant, source: HarnessProbeSource? = nil,
    validity: HarnessCacheValidityScope = .all)
}
