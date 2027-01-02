import Foundation
import Observation

enum HarnessDefaultEffort: Equatable {
  case unset
  case saved(String)
}

@MainActor
struct HarnessDefaultEffortSource {
  struct ConnectedContext {
    let target: HarnessProbeSource
    var allowsProbing = true
    let reportedEffort: (String) -> HarnessEffortCandidates?
    let openingEffort: String?
  }

  let configStore: HarnessConfigStore
  let probeStore: HarnessModelProbeStore
  let folder: @MainActor () -> String
  let probeSource: @MainActor (HarnessAgentKind) -> HarnessProbeSource?
  var connectedContext: @MainActor (HarnessAgentKind) -> ConnectedContext? = { _ in nil }

  func target(for kind: HarnessAgentKind) -> HarnessProbeSource? {
    if let connected = connectedContext(kind) {
      return connected.target
    }
    return probeSource(kind)?.inDirectory(folder())
  }

  func matchesConfiguration(_ target: HarnessProbeSource, for kind: HarnessAgentKind) -> Bool {
    if let connected = connectedContext(kind) {
      return connected.target.hasSameTarget(as: target)
    }
    return self.target(for: kind)?.hasSameConfiguration(as: target) == true
  }

  func matches(_ target: HarnessProbeSource, for kind: HarnessAgentKind) -> Bool {
    if let connected = connectedContext(kind) {
      return connected.target.hasSameTarget(as: target)
    }
    return self.target(for: kind)?.hasSameTargetAndConfiguration(as: target) == true
  }

  func candidates(
    for target: HarnessProbeSource, kind: HarnessAgentKind, model: String
  ) -> HarnessEffortCandidates? {
    if let connected = connectedContext(kind), target.hasSameTarget(as: connected.target) {
      return probeStore.effortCatalog.connectedCandidates(for: target, model: model)
        ?? connected.reportedEffort(model)
    }
    return probeStore.effortCatalog.candidates(for: target, model: model)
  }

  func candidates(for kind: HarnessAgentKind, model: String) -> HarnessEffortCandidates? {
    guard let source = target(for: kind) else { return nil }
    return candidates(for: source, kind: kind, model: model)
  }

  func current(kind: HarnessAgentKind, model: String) -> HarnessDefaultEffort? {
    guard candidates(for: kind, model: model)?.options.isEmpty != true else { return nil }
    return configStore.defaultEffort(kind: kind, model: model).map { .saved($0) } ?? .unset
  }
}

@MainActor
@Observable
final class HarnessDefaultEffortEditor {
  let kind: HarnessAgentKind
  let model: String
  private(set) var saveError: String?

  @ObservationIgnored private let source: HarnessDefaultEffortSource
  @ObservationIgnored private let localization: LocalizationStore
  @ObservationIgnored private let loader: HarnessEffortLoader
  private var target: HarnessProbeSource?
  @ObservationIgnored private var observer: UUID?
  private var choices: HarnessEffortCandidates?

  init(
    kind: HarnessAgentKind,
    model: String,
    source: HarnessDefaultEffortSource,
    localization: LocalizationStore
  ) {
    self.kind = kind
    self.model = model
    self.source = source
    self.localization = localization
    target = source.target(for: kind)
    choices = source.candidates(for: kind, model: model)
    loader = HarnessEffortLoader(
      kind: kind, model: model, source: source,
      localization: localization)
    loader.onFetched = { [weak self] settled, candidates in
      self?.target = settled
      self?.choices = candidates
    }
    let catalog = source.probeStore.effortCatalog
    observer = catalog.observe { [weak self] updated, origin, reportedModel in
      guard let self, updated == kind, reportedModel == nil || reportedModel == model,
        let target = self.target,
        origin?.hasSameTarget(as: target) != false
      else { return }
      let next = self.source.candidates(for: target, kind: kind, model: model)
      if reportedModel != nil, next == nil { return }
      self.choices = next
    }
  }

  isolated deinit {
    if let observer { source.probeStore.effortCatalog.removeObserver(observer) }
  }

  private var savedValue: String? { source.configStore.defaultEffort(kind: kind, model: model) }

  var content: HarnessEffortListContent {
    let matches = target.map { source.matches($0, for: kind) } ?? false
    return .defaultEffort(
      candidates: matches ? choices : nil, saved: savedValue,
      cliSetting: matches ? loader.cliSetting : nil, fetch: matches ? loader.fetch : .finished,
      localization: localization)
  }

  func save(_ value: String?) -> Bool {
    do {
      try source.configStore.setDefaultEffort(value, kind: kind, model: model)
      saveError = nil
      return true
    } catch {
      saveError = HarnessSettingsContext.sanitizedStoreError(error, l10n: localization)
      return false
    }
  }
}
