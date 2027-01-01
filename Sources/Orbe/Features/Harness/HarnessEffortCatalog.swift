import Foundation
import Observation

@MainActor
@Observable
final class HarnessEffortCatalog {
  private struct Report {
    let source: HarnessProbeSource?
    let timestamp: ContinuousClock.Instant
    let candidates: HarnessEffortCandidates?

    func matches(_ target: HarnessProbeSource?) -> Bool {
      guard let source, let target else { return source == nil && target == nil }
      return source.hasSameTarget(as: target)
    }

    func matchesLookup(_ target: HarnessProbeSource) -> Bool {
      source?.hasSameTarget(as: target) ?? true
    }
  }

  private struct Fetch {
    let startedAt: ContinuousClock.Instant
    let source: HarnessProbeSource?
    var expiredWorkspaces: Set<UUID> = []
    var choices: [String: HarnessEffortCandidates]

    func matches(_ target: HarnessProbeSource) -> Bool {
      guard let source else { return true }
      return source.hasSameTarget(as: target) && source.globalGeneration == target.globalGeneration
        && target.workspaceId.map(expiredWorkspaces.contains) != true
    }

    func matchesTarget(_ target: HarnessProbeSource) -> Bool {
      source?.hasSameTarget(as: target) ?? true
    }
  }

  private(set) var candidates: [HarnessAgentKind: [String: HarnessEffortCandidates]]
  private(set) var revision: UInt64 = 0
  private var openingEfforts: [(source: HarnessProbeSource, value: String)] = []
  private var fetches: [HarnessAgentKind: [Fetch]] = [:]
  private var reports: [HarnessAgentKind: [String: [Report]]] = [:]
  @ObservationIgnored private var observers:
    [UUID: (HarnessAgentKind, HarnessProbeSource?, String?) -> Void] = [:]
  @ObservationIgnored private let store: HarnessConversationStore?

  init(store: HarnessConversationStore? = nil) {
    self.store = store
    candidates = store?.loadEffortCandidates() ?? [:]
  }

  func observe(_ receive: @escaping (HarnessAgentKind, HarnessProbeSource?, String?) -> Void)
    -> UUID
  {
    let id = UUID()
    observers[id] = receive
    return id
  }

  func removeObserver(_ id: UUID) {
    observers[id] = nil
  }

  func candidates(for source: HarnessProbeSource, model: String) -> HarnessEffortCandidates? {
    if source.kind == .agy {
      if let choices = reportedCandidates(for: source, model: model) {
        return choices
      }
      return currentFetch(for: source)?[model]
    }
    if let fetched = currentFetch(for: source)?[model] {
      return fetched
    }
    return reportedCandidates(for: source, model: model)
  }

  func connectedCandidates(
    for source: HarnessProbeSource, model: String
  ) -> HarnessEffortCandidates? {
    if source.kind == .agy {
      if let choices = reportedCandidates(for: source, model: model) {
        return choices
      }
      return connectedFetch(for: source)?[model]
    }
    if let fetched = connectedFetch(for: source)?[model] {
      return fetched
    }
    return reportedCandidates(for: source, model: model)
  }

  func fetchedCandidates(for source: HarnessProbeSource) -> [String: HarnessEffortCandidates] {
    currentFetch(for: source) ?? [:]
  }

  func listedEfforts(
    for source: HarnessProbeSource, fallback: [String: HarnessEffortCandidates] = [:]
  ) -> [String: [String]] {
    (currentFetch(for: source) ?? fallback).compactMapValues { $0.fetchedOptions?.map(\.value) }
  }

  func recommendedEfforts(for source: HarnessProbeSource) -> [String: String] {
    (currentFetch(for: source) ?? [:]).compactMapValues(\.recommended)
  }

  func recommendedEfforts(forConnected source: HarnessProbeSource) -> [String: String] {
    (connectedFetch(for: source) ?? [:]).compactMapValues(\.recommended)
  }

  private func currentFetch(for source: HarnessProbeSource) -> [String: HarnessEffortCandidates]? {
    fetches[source.kind]?.first { $0.matches(source) }?.choices
  }

  private func connectedFetch(
    for source: HarnessProbeSource
  ) -> [String: HarnessEffortCandidates]? {
    fetches[source.kind]?.first { $0.matchesTarget(source) }?.choices
  }

  private func reportedCandidates(
    for source: HarnessProbeSource, model: String
  ) -> HarnessEffortCandidates? {
    reports[source.kind]?[model]?.first { $0.matchesLookup(source) }?.candidates
  }

  func openingEffort(for source: HarnessProbeSource) -> String? {
    openingEfforts.first { $0.source.hasSameTarget(as: source) }?.value
  }

  func record(_ observation: HarnessEffortObservation) {
    switch observation {
    case .opened(let source, let effort):
      guard source.kind == .agy else { return }
      openingEfforts.removeAll { $0.source.hasSameTarget(as: source) }
      if let effort { openingEfforts.append((source, effort)) }
      revision &+= 1
    case .reported(let kind, let model, let effort, let connectedAt, let source):
      guard HarnessIdentifier.isValidModelName(model) else { return }
      let reported = effort?.selectableOptions(for: kind) ?? []
      let known =
        candidates[kind]?[model] ?? HarnessEffortCandidates(options: [], recommended: nil)
      let index = fetches[kind]?.firstIndex { fetch in
        guard let source else { return true }
        return fetch.matchesTarget(source)
      }
      let fetch = index.flatMap { fetches[kind]?[$0] }
      let hasAnyFetch = !(fetches[kind]?.isEmpty ?? true)
      let updatesFetched = fetch.map { connectedAt >= $0.startedAt } ?? false
      recordReport(
        .init(
          options: reported, kind: kind, model: model, source: source, timestamp: connectedAt,
          recommended: updatesFetched ? fetch?.choices[model]?.recommended : nil,
          preservesEmpty: kind != .agy))
      let preservesFetchedOptions =
        hasAnyFetch && known.isFetched && (kind == .agy || !updatesFetched)
      let options =
        preservesFetchedOptions ? known.options.fillingDetails(from: reported) : reported
      let updated = HarnessEffortCandidates(
        options: options, recommended: known.recommended, isFetched: hasAnyFetch && known.isFetched)
      if let index, let previous = fetch?.choices[model] {
        fetches[kind]?[index].choices[model] = HarnessEffortCandidates(
          options: kind == .agy || !updatesFetched
            ? previous.options.fillingDetails(from: reported) : reported,
          recommended: previous.recommended, isFetched: true)
      }
      save([model: updated], for: kind)
      revision &+= 1
      for receive in observers.values { receive(kind, source, model) }
    }
  }

  private struct ReportUpdate {
    let options: [HarnessEffortOption]
    let kind: HarnessAgentKind
    let model: String
    let source: HarnessProbeSource?
    let timestamp: ContinuousClock.Instant
    let recommended: String?
    let preservesEmpty: Bool
  }

  private func recordReport(_ update: ReportUpdate) {
    var list = reports[update.kind]?[update.model] ?? []
    let index = list.firstIndex { $0.matches(update.source) }
    if let index, list[index].timestamp > update.timestamp {
      let previous = list[index]
      guard let known = previous.candidates else { return }
      list[index] = Report(
        source: update.source, timestamp: previous.timestamp,
        candidates: .init(
          options: known.options.fillingDetails(from: update.options),
          recommended: known.recommended))
    } else {
      if let index { list.remove(at: index) }
      let choices =
        update.options.isEmpty && !update.preservesEmpty
        ? nil : HarnessEffortCandidates(options: update.options, recommended: update.recommended)
      list.append(Report(source: update.source, timestamp: update.timestamp, candidates: choices))
    }
    reports[update.kind, default: [:]][update.model] = list
  }

  @discardableResult
  func recordFetched(
    _ fetched: [String: HarnessEffortCandidates], for kind: HarnessAgentKind,
    startedAt: ContinuousClock.Instant, source: HarnessProbeSource? = nil
  ) -> [String: HarnessEffortCandidates] {
    for model in fetched.keys {
      if let source {
        recordReport(
          .init(
            options: [], kind: kind, model: model, source: source, timestamp: startedAt,
            recommended: nil, preservesEmpty: false))
      } else {
        reports[kind]?[model] = nil
      }
    }
    var confirmed: [String: HarnessEffortCandidates] = [:]
    for (model, latest) in fetched {
      let known = candidates[kind]?[model]?.options ?? []
      confirmed[model] = HarnessEffortCandidates(
        options: latest.options.fillingDetails(from: known), recommended: latest.recommended,
        isFetched: true)
    }
    fetches[kind, default: []].removeAll { previous in
      guard let source, let other = previous.source else { return true }
      return source.hasSameTarget(as: other)
    }
    fetches[kind, default: []].insert(
      .init(startedAt: startedAt, source: source, choices: confirmed), at: 0)
    save(unfetchedCandidates(of: kind).merging(confirmed) { $1 }, for: kind)
    revision &+= 1
    for receive in observers.values { receive(kind, source, nil) }
    return confirmed
  }

  func markUnfetched(
    for kind: HarnessAgentKind, scope: HarnessAdapterInvalidationScope = .all
  ) {
    switch scope {
    case .all:
      reports[kind] = nil
      if kind == .agy { openingEfforts.removeAll() }
      fetches[kind] = nil
      clearPersistedFetchedFlags(for: kind)
    case .installation:
      if var byModel = reports[kind] {
        for model in Array(byModel.keys) {
          byModel[model]?.removeAll {
            $0.source == nil || $0.source?.customAdapterCommand == nil
          }
          if byModel[model]?.isEmpty == true { byModel[model] = nil }
        }
        reports[kind] = byModel.isEmpty ? nil : byModel
      }
      if kind == .agy {
        openingEfforts.removeAll { $0.source.customAdapterCommand == nil }
      }
      fetches[kind] = nil
      clearPersistedFetchedFlags(for: kind)
    case .workspace(let id, _, let commands):
      if var list = fetches[kind] {
        list.removeAll { $0.source == nil }
        for index in list.indices {
          guard let source = list[index].source,
            commands.includes(source.customAdapterCommand)
          else { continue }
          list[index].expiredWorkspaces.insert(id)
        }
        fetches[kind] = list.isEmpty ? nil : list
      }
      if fetches[kind]?.isEmpty != false {
        clearPersistedFetchedFlags(for: kind)
      }
    }
    revision &+= 1
    for receive in observers.values { receive(kind, nil, nil) }
  }

  private func clearPersistedFetchedFlags(for kind: HarnessAgentKind) {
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
