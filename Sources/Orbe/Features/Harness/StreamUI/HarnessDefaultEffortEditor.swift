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
  var customAdapterCommand: @MainActor (HarnessAgentKind) -> String?? = { _ in nil }

  var catalog: HarnessEffortCatalog { probeStore.effortCatalog }

  func current(kind: HarnessAgentKind, model: String) -> HarnessDefaultEffort? {
    guard catalog.candidates(for: kind, model: model)?.options.isEmpty != true else { return nil }
    return configStore.defaultEffort(kind: kind, model: model).map { .saved($0) } ?? .unset
  }
}

extension HarnessDefaultEffortSource {
  init(runtime: HarnessRuntime, folder: @escaping @MainActor () -> String) {
    self.init(
      configStore: runtime.configStore, probeStore: runtime.modelProbeStore, folder: folder)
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
      needsCandidates: source.catalog.candidates(for: kind, model: model)?.isFetched != true,
      localization: localization)
  }

  private var savedValue: String? { source.configStore.defaultEffort(kind: kind, model: model) }

  var content: HarnessEffortListContent {
    .defaultEffort(
      candidates: source.catalog.candidates(for: kind, model: model), saved: savedValue,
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
