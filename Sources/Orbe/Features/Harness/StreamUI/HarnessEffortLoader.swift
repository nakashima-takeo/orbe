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
  var onFetched: @MainActor (HarnessProbeSource, HarnessEffortCandidates?) -> Void = { _, _ in }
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
    let existing = source.candidates(for: target, kind: kind, model: model)
    let needsCandidates = kind == .agy ? existing == nil : existing?.isFetched != true
    fetch = needsCandidates ? .running : .finished
    task = Task { [weak self] in
      guard source.matches(target, for: kind) else {
        self?.fetch = .finished
        return
      }
      let command = target.customAdapterCommand
      var settled = target
      var candidates = source.candidates(for: target, kind: kind, model: model)
      if needsCandidates {
        let response = await source.probeStore.fetchModelsAfterInstall(
          for: kind, customAdapterCommand: .some(command), workspaceId: target.workspaceId,
          cwd: source.folder(),
          condition: .effortsMissing(model: model))
        guard !Task.isCancelled else { return }
        guard source.matches(response.source, for: kind) else {
          self?.fetch = .finished
          return
        }
        self?.finishFetch(response.result, fallback: localization.string(.harnessEffortUnavailable))
        settled = response.source
        candidates = source.candidates(for: settled, kind: kind, model: model)
        if candidates == nil {
          switch response.result {
          case .fetched(_, _, let efforts), .alreadyAvailable(_, let efforts):
            candidates = efforts[model]
          case .failed, .invalidated: break
          }
        }
        self?.onFetched(settled, candidates)
      }
      guard needsCLISetting, !Task.isCancelled else { return }
      let connected = source.connectedContext(kind).flatMap {
        $0.target.hasSameTarget(as: settled)
          ? HarnessModelProbeStore.ConnectedEffortQuery(openingEffort: $0.openingEffort) : nil
      }
      let value = await source.probeStore.fetchCLIEffort(
        for: kind, model: model, folder: source.folder(), customAdapterCommand: .some(command),
        workspaceId: target.workspaceId, fallback: candidates, connected: connected)
      guard !Task.isCancelled, source.matches(settled, for: kind) else { return }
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
