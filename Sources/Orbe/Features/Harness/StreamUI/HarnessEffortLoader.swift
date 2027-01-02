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

  private struct LoadRequest {
    let kind: HarnessAgentKind
    let model: String
    let target: HarnessProbeSource
    let source: HarnessDefaultEffortSource
    let needsCandidates: Bool
    let needsCLISetting: Bool
    let fallbackMessage: String
  }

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
    let connected = source.connectedContext(kind)
    let allowsProbing = connected?.allowsProbing ?? true
    let existing = source.candidates(for: target, kind: kind, model: model)
    let needsCandidates =
      allowsProbing && (kind == .agy ? existing == nil : existing?.isFetched != true)
    fetch = needsCandidates ? .running : .finished
    guard allowsProbing else {
      if needsCLISetting {
        cliSetting = Self.openingEffortValue(
          kind: kind, model: model, folder: source.folder(),
          connected: connected, candidates: existing)
      }
      return
    }
    let request = LoadRequest(
      kind: kind, model: model, target: target, source: source,
      needsCandidates: needsCandidates, needsCLISetting: needsCLISetting,
      fallbackMessage: localization.string(.harnessEffortUnavailable))
    task = Task { [weak self] in
      await Self.run(request, loader: { [weak self] in self })
    }
  }

  deinit {
    task?.cancel()
  }

  private static func run(
    _ request: LoadRequest, loader: @MainActor @escaping () -> HarnessEffortLoader?
  ) async {
    let kind = request.kind
    let model = request.model
    let target = request.target
    let source = request.source
    guard source.matchesConfiguration(target, for: kind) else {
      loader()?.fetch = .finished
      return
    }
    var settled = target
    var candidates = source.candidates(for: target, kind: kind, model: model)
    if let currentConnected = source.connectedContext(kind), !currentConnected.allowsProbing {
      loader()?.fetch = .finished
      if request.needsCLISetting {
        loader()?.cliSetting = openingEffortValue(
          kind: kind, model: model, folder: source.folder(),
          connected: currentConnected, candidates: candidates)
      }
      return
    }
    if request.needsCandidates {
      let response = await source.probeStore.fetchModelsAfterInstall(
        for: kind, customAdapterCommand: .some(target.customAdapterCommand),
        workspaceId: target.workspaceId, cwd: source.folder(),
        condition: .effortsMissing(model: model))
      guard !Task.isCancelled else { return }
      guard source.matches(response.source, for: kind) else {
        loader()?.fetch = .finished
        return
      }
      loader()?.finishFetch(response.result, fallback: request.fallbackMessage)
      settled = response.source
      candidates = resolvedCandidates(from: response, kind: kind, model: model, source: source)
      loader()?.onFetched(settled, candidates)
    }
    guard request.needsCLISetting, !Task.isCancelled else { return }
    let value = await resolveCLISetting(request, settled: settled, candidates: candidates)
    guard !Task.isCancelled, source.matches(settled, for: kind) else { return }
    loader()?.cliSetting = value
  }

  private static func resolvedCandidates(
    from response: HarnessModelProbeResponse,
    kind: HarnessAgentKind, model: String, source: HarnessDefaultEffortSource
  ) -> HarnessEffortCandidates? {
    if let cached = source.candidates(for: response.source, kind: kind, model: model) {
      return cached
    }
    switch response.result {
    case .fetched(_, _, let efforts), .alreadyAvailable(_, let efforts):
      return efforts[model]
    case .failed, .invalidated:
      return nil
    }
  }

  private static func resolveCLISetting(
    _ request: LoadRequest, settled: HarnessProbeSource, candidates: HarnessEffortCandidates?
  ) async -> String? {
    let source = request.source
    let connected = source.connectedContext(request.kind).flatMap {
      $0.target.hasSameTarget(as: settled) ? $0 : nil
    }
    if let connected, !connected.allowsProbing {
      return openingEffortValue(
        kind: request.kind, model: request.model, folder: source.folder(),
        connected: connected, candidates: candidates)
    }
    let query = connected.map {
      HarnessModelProbeStore.ConnectedEffortQuery(openingEffort: $0.openingEffort)
    }
    return await source.probeStore.fetchCLIEffort(
      for: request.kind, model: request.model, folder: source.folder(),
      customAdapterCommand: .some(request.target.customAdapterCommand),
      workspaceId: request.target.workspaceId, fallback: candidates, connected: query)
  }

  private static func openingEffortValue(
    kind: HarnessAgentKind, model: String, folder: String,
    connected: HarnessDefaultEffortSource.ConnectedContext?,
    candidates: HarnessEffortCandidates?
  ) -> String? {
    guard let opening = connected?.openingEffort, let options = candidates?.options else {
      return nil
    }
    return HarnessCLIEffortQuery(
      kind: kind, model: model, cwd: folder, options: options,
      recommended: candidates?.recommended
    ).value(atOpening: opening)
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
