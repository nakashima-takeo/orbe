import Foundation
import Observation

enum HarnessEffortFetchState: Equatable {
  case running
  case failed(String, key: L10nKey? = nil)
  case finished
}

@MainActor
@Observable
final class HarnessEffortLoader {
  var onFetched: @MainActor (HarnessProbeSource) -> Void = { _ in }
  private(set) var fetch: HarnessEffortFetchState
  private(set) var cliSetting: String?
  @ObservationIgnored private var task: Task<Void, Never>?

  init(
    kind: HarnessAgentKind,
    model: String,
    source: HarnessDefaultEffortSource,
    needsCLISetting: Bool = true,
    localization: LocalizationStore
  ) {
    guard let target = source.target(for: kind) else {
      fetch = .failed(localization.string(.harnessEffortUnavailable))
      return
    }
    let needsCandidates =
      source.probeStore.effortCatalog.candidates(for: target, model: model)?.isFetched != true
    fetch = needsCandidates ? .running : .finished
    task = Task { [weak self] in
      let command = target.customAdapterCommand
      if needsCandidates {
        let response = await source.probeStore.fetchModelsAfterInstall(
          for: kind, customAdapterCommand: .some(command), workspaceId: target.workspaceId,
          cwd: source.folder(),
          condition: .effortsMissing(model: model))
        guard !Task.isCancelled else { return }
        guard target.hasSameConfiguration(as: response.source),
          let current = source.target(for: kind),
          current.hasSameTargetAndConfiguration(as: response.source)
        else {
          self?.fetch = .finished
          return
        }
        self?.finishFetch(response.result, fallback: localization.string(.harnessEffortUnavailable))
        self?.onFetched(response.source)
      }
      guard needsCLISetting, !Task.isCancelled else { return }
      let value = await source.probeStore.fetchCLIEffort(
        for: kind, model: model, folder: source.folder(), customAdapterCommand: .some(command))
      guard !Task.isCancelled else { return }
      self?.cliSetting = value
    }
  }

  deinit {
    task?.cancel()
  }

  private func finishFetch(_ result: HarnessModelProbeResult, fallback: String) {
    if case .failed(let reason, let key) = result {
      fetch = .failed(
        HarnessTextSanitizer.sanitizeErrorMessage(reason, fallback: fallback), key: key)
    } else {
      fetch = .finished
    }
  }
}
