import Foundation
import Observation

enum HarnessDefaultEffort: Equatable {
  case unset
  case saved(String)
}

@MainActor
struct HarnessDefaultEffortSource {
  let configStore: HarnessConfigStore
  let catalog: HarnessEffortCatalog
  let probeStore: HarnessModelProbeStore
  let folder: String
  var customAdapterCommand: @MainActor (HarnessAgentKind) -> String?? = { _ in nil }

  func current(kind: HarnessAgentKind, model: String) -> HarnessDefaultEffort? {
    guard catalog.candidates(for: kind, model: model)?.options.isEmpty != true else { return nil }
    return configStore.defaultEffort(kind: kind, model: model).map { .saved($0) } ?? .unset
  }
}

extension HarnessDefaultEffortSource {
  init(runtime: HarnessRuntime, folder: String) {
    self.init(
      configStore: runtime.configStore, catalog: runtime.effortCatalog,
      probeStore: runtime.modelProbeStore, folder: folder)
  }
}

@MainActor
@Observable
final class HarnessDefaultEffortEditor {
  let kind: HarnessAgentKind
  let model: String
  private(set) var saveError: String?
  private var fetch: HarnessEffortFetchState
  private var cliSetting: String?

  @ObservationIgnored private let source: HarnessDefaultEffortSource
  @ObservationIgnored private let localization: LocalizationStore
  @ObservationIgnored private var loadTask: Task<Void, Never>?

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
    fetch = source.catalog.candidates(for: kind, model: model) == nil ? .running : .finished
    loadTask = makeLoadTask()
  }

  deinit {
    loadTask?.cancel()
  }

  var savedValue: String? { source.configStore.defaultEffort(kind: kind, model: model) }

  var content: HarnessEffortListContent {
    .defaultEffort(
      candidates: source.catalog.candidates(for: kind, model: model), saved: savedValue,
      cliSetting: cliSetting, fetch: fetch, localization: localization)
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

  private func makeLoadTask() -> Task<Void, Never> {
    let needsFetch = fetch == .running
    return Task { [weak self, source, kind, model] in
      let command = source.customAdapterCommand(kind)
      if needsFetch {
        let result = await source.probeStore.fetchModelsAfterInstall(
          for: kind, customAdapterCommand: command, condition: .effortsMissing(model: model))
        guard !Task.isCancelled else { return }
        self?.finishFetch(result)
      }
      let value = await source.probeStore.fetchCLIEffort(
        for: kind, model: model, folder: source.folder, customAdapterCommand: command)
      guard !Task.isCancelled else { return }
      self?.cliSetting = value
    }
  }

  private func finishFetch(_ result: HarnessModelProbeResult) {
    if case .failed(let reason) = result {
      fetch = .failed(
        HarnessTextSanitizer.sanitizeErrorMessage(
          reason, fallback: localization.string(.harnessEffortUnavailable)))
    } else {
      fetch = .finished
    }
  }
}
