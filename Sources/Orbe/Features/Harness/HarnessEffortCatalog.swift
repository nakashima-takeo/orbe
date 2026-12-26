import Observation

@MainActor
@Observable
final class HarnessEffortCatalog {
  private var candidates: [HarnessAgentKind: [String: HarnessEffortCandidates]]
  private var openingEfforts: [HarnessAgentKind: String] = [:]
  @ObservationIgnored private let store: HarnessConversationStore?

  init(store: HarnessConversationStore? = nil) {
    self.store = store
    candidates = store?.loadEffortCandidates() ?? [:]
  }

  func candidates(for kind: HarnessAgentKind, model: String) -> HarnessEffortCandidates? {
    candidates[kind]?[model]
  }

  func openingEffort(for kind: HarnessAgentKind) -> String? {
    openingEfforts[kind]
  }

  var recommendedEfforts: [HarnessAgentKind: [String: String]] {
    candidates.mapValues { $0.compactMapValues(\.recommended) }
  }

  func record(_ observation: HarnessEffortObservation) {
    switch observation {
    case .opened(let kind, let effort):
      openingEfforts[kind] = effort
    case .reported(let kind, let model, let effort):
      guard HarnessIdentifier.isValidModelName(model) else { return }
      let options = (effort?.options ?? []).filter { kind != .claude || $0.value != "default" }
      let recommended = candidates[kind]?[model]?.recommended
      save([model: HarnessEffortCandidates(options: options, recommended: recommended)], for: kind)
    }
  }

  func recordFetched(_ fetched: [String: HarnessEffortCandidates], for kind: HarnessAgentKind) {
    var updates: [String: HarnessEffortCandidates] = [:]
    for (model, latest) in fetched {
      let known = candidates[kind]?[model]?.options ?? []
      let options = latest.options.map {
        HarnessEffortOption(value: $0.value, detail: $0.detail ?? known.option($0.value)?.detail)
      }
      updates[model] = HarnessEffortCandidates(options: options, recommended: latest.recommended)
    }
    save(updates, for: kind)
  }

  private func save(_ updates: [String: HarnessEffortCandidates], for kind: HarnessAgentKind) {
    let changed = updates.filter { candidates[kind]?[$0.key] != $0.value }
    guard !changed.isEmpty, store?.saveEffortCandidates(changed, kind: kind) != false else {
      return
    }
    candidates[kind, default: [:]].merge(changed) { $1 }
  }
}
