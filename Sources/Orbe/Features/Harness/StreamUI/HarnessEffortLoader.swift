import Foundation
import Observation

enum HarnessEffortFetchState: Equatable {
  case running
  case failed(String)
  case finished
}

@MainActor
@Observable
final class HarnessEffortLoader {
  private(set) var fetch: HarnessEffortFetchState
  private(set) var cliSetting: String?
  @ObservationIgnored private var task: Task<Void, Never>?

  init(
    kind: HarnessAgentKind,
    model: String,
    source: HarnessDefaultEffortSource,
    needsCandidates: Bool,
    needsCLISetting: Bool = true,
    localization: LocalizationStore,
    onFetched: @escaping @MainActor () -> Void = {}
  ) {
    fetch = needsCandidates ? .running : .finished
    task = Task { [weak self] in
      let command = source.customAdapterCommand(kind)
      if needsCandidates {
        let result = await source.probeStore.fetchModelsAfterInstall(
          for: kind, customAdapterCommand: command, condition: .effortsMissing(model: model))
        guard !Task.isCancelled else { return }
        self?.finishFetch(result, fallback: localization.string(.harnessEffortUnavailable))
        onFetched()
      }
      guard needsCLISetting, !Task.isCancelled else { return }
      let value = await source.probeStore.fetchCLIEffort(
        for: kind, model: model, folder: source.folder(), customAdapterCommand: command)
      guard !Task.isCancelled else { return }
      self?.cliSetting = value
    }
  }

  deinit {
    task?.cancel()
  }

  private func finishFetch(_ result: HarnessModelProbeResult, fallback: String) {
    if case .failed(let reason) = result {
      fetch = .failed(HarnessTextSanitizer.sanitizeErrorMessage(reason, fallback: fallback))
    } else {
      fetch = .finished
    }
  }
}
