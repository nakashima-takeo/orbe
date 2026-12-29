import Observation

@MainActor
@Observable
final class HarnessEffortCatalog {
  private(set) var candidates: [HarnessAgentKind: [String: HarnessEffortCandidates]]
  private var openingEfforts: [HarnessAgentKind: String] = [:]
  @ObservationIgnored private var fetchStarts: [HarnessAgentKind: ContinuousClock.Instant] = [:]
  @ObservationIgnored private let store: HarnessConversationStore?

  init(store: HarnessConversationStore? = nil) {
    self.store = store
    candidates = store?.loadEffortCandidates() ?? [:]
  }

  func candidates(for kind: HarnessAgentKind, model: String) -> HarnessEffortCandidates? {
    candidates[kind]?[model]
  }

  func hasFetchedCandidates(for kind: HarnessAgentKind) -> Bool {
    candidates[kind]?.values.contains(where: \.isFetched) ?? false
  }

  func openingEffort(for kind: HarnessAgentKind) -> String? {
    openingEfforts[kind]
  }

  var recommendedEfforts: [HarnessAgentKind: [String: String]] {
    candidates.mapValues { $0.filter(\.value.isFetched).compactMapValues(\.recommended) }
  }

  func record(_ observation: HarnessEffortObservation) {
    switch observation {
    case .opened(let kind, let effort):
      openingEfforts[kind] = effort
    case .reported(let kind, let model, let effort, let connectedAt):
      guard HarnessIdentifier.isValidModelName(model) else { return }
      let reported = effort?.selectableOptions(for: kind) ?? []
      let known =
        candidates[kind]?[model] ?? HarnessEffortCandidates(options: [], recommended: nil)
      let isOlderThanFetch = fetchStarts[kind].map { connectedAt < $0 } ?? false
      let options =
        known.isFetched && isOlderThanFetch
        ? known.options.fillingDetails(from: reported) : reported
      let updated = HarnessEffortCandidates(
        options: options, recommended: known.recommended, isFetched: known.isFetched)
      save([model: updated], for: kind)
    }
  }

  func recordFetched(
    _ fetched: [String: HarnessEffortCandidates], for kind: HarnessAgentKind,
    startedAt: ContinuousClock.Instant
  ) {
    fetchStarts[kind] = startedAt
    var updates = unfetchedCandidates(of: kind)
    for (model, latest) in fetched {
      let known = candidates[kind]?[model]?.options ?? []
      updates[model] = HarnessEffortCandidates(
        options: latest.options.fillingDetails(from: known), recommended: latest.recommended,
        isFetched: true)
    }
    save(updates, for: kind)
  }

  func markUnfetched(for kind: HarnessAgentKind) {
    let unfetched = unfetchedCandidates(of: kind)
    let unsupported = unfetched.filter(\.value.options.isEmpty)
    save(
      unfetched.filter { !$0.value.options.isEmpty }, removing: Set(unsupported.keys), for: kind)
  }

  private func unfetchedCandidates(of kind: HarnessAgentKind) -> [String: HarnessEffortCandidates] {
    (candidates[kind] ?? [:]).mapValues {
      HarnessEffortCandidates(options: $0.options, recommended: $0.recommended)
    }
  }

  private func save(
    _ updates: [String: HarnessEffortCandidates], removing removed: Set<String> = [],
    for kind: HarnessAgentKind
  ) {
    let known = candidates[kind] ?? [:]
    let changed = updates.filter { known[$0.key] != $0.value }
    guard !changed.isEmpty || !removed.isEmpty else { return }
    candidates[kind] = known.merging(changed) { $1 }.filter { !removed.contains($0.key) }
    store?.saveEffortCandidates(changed, removing: removed, kind: kind)
  }
}
