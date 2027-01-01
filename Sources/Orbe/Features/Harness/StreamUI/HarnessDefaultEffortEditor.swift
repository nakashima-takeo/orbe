import Foundation
import Observation

enum HarnessDefaultEffort: Equatable {
  case unset
  case saved(String)
}

@MainActor
struct HarnessDefaultEffortSource {
  let configStore: HarnessConfigStore
  let probeStore: HarnessModelProbeStore
  let folder: @MainActor () -> String
  let probeSource: @MainActor (HarnessAgentKind) -> HarnessProbeSource?

  func candidates(for kind: HarnessAgentKind, model: String) -> HarnessEffortCandidates? {
    guard let source = probeSource(kind) else { return nil }
    return probeStore.effortCatalog.candidates(for: source, model: model)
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
    loader = HarnessEffortLoader(
      kind: kind, model: model, source: source,
      localization: localization)
  }

  private var savedValue: String? { source.configStore.defaultEffort(kind: kind, model: model) }

  var content: HarnessEffortListContent {
    .defaultEffort(
      candidates: source.candidates(for: kind, model: model), saved: savedValue,
      cliSetting: loader.cliSetting, fetch: loader.fetch, localization: localization)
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
