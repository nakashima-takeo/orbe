import Foundation
import Observation

@MainActor
@Observable
final class HarnessEffortCatalog {
  private struct Report {
    let source: HarnessProbeSource
    let timestamp: ContinuousClock.Instant
    let candidates: HarnessEffortCandidates?
  }

  private struct Fetch {
    let startedAt: ContinuousClock.Instant
    let source: HarnessProbeSource?
    var choices: [String: HarnessEffortCandidates]

    func matches(_ target: HarnessProbeSource) -> Bool {
      guard let source else { return true }
      return source.hasSameTarget(as: target) && source.globalGeneration == target.globalGeneration
        && (source.workspaceId != target.workspaceId
          || source.workspaceGeneration == target.workspaceGeneration)
    }
  }

  private(set) var candidates: [HarnessAgentKind: [String: HarnessEffortCandidates]]
  private var openingEfforts: [(source: HarnessProbeSource, value: String)] = []
  private var fetches: [HarnessAgentKind: [Fetch]] = [:]
  private var agyReports: [String: [Report]] = [:]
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

  func candidates(for kind: HarnessAgentKind, model: String) -> HarnessEffortCandidates? {
    candidates[kind]?[model]
  }

  func candidates(for source: HarnessProbeSource, model: String) -> HarnessEffortCandidates? {
    if source.kind == .agy,
      let report = agyReports[model]?.first(where: { $0.source.hasSameTarget(as: source) }),
      let choices = report.candidates
    {
      return choices
    }
    if source.kind != .agy, let known = candidates[source.kind]?[model], !known.isFetched {
      return known
    }
    return currentFetch(for: source)?[model]
  }

  func fetchedCandidates(for source: HarnessProbeSource) -> [String: HarnessEffortCandidates] {
    currentFetch(for: source) ?? [:]
  }

  func listedEfforts(
    for source: HarnessProbeSource, fallback: [String: HarnessEffortCandidates] = [:]
  ) -> [String: [String]] {
    (currentFetch(for: source) ?? fallback).compactMapValues { $0.fetchedOptions?.map(\.value) }
  }

  private func currentFetch(for source: HarnessProbeSource) -> [String: HarnessEffortCandidates]? {
    fetches[source.kind]?.first { $0.matches(source) }?.choices
  }

  func openingEffort(for source: HarnessProbeSource) -> String? {
    openingEfforts.first { $0.source.hasSameTarget(as: source) }?.value
  }

  var recommendedEfforts: [HarnessAgentKind: [String: String]] {
    candidates.mapValues { $0.filter(\.value.isFetched).compactMapValues(\.recommended) }
  }

  func record(_ observation: HarnessEffortObservation) {
    switch observation {
    case .opened(let source, let effort):
      guard source.kind == .agy else { return }
      openingEfforts.removeAll { $0.source.hasSameTarget(as: source) }
      if let effort { openingEfforts.append((source, effort)) }
    case .reported(let kind, let model, let effort, let connectedAt, let source):
      guard HarnessIdentifier.isValidModelName(model) else { return }
      let reported = effort?.selectableOptions(for: kind) ?? []
      let known =
        candidates[kind]?[model] ?? HarnessEffortCandidates(options: [], recommended: nil)
      let index = fetches[kind]?.firstIndex { fetch in
        guard let source else { return true }
        return fetch.source?.hasSameTarget(as: source) != false
      }
      let fetch = index.flatMap { fetches[kind]?[$0] }
      let updatesFetched = fetch.map { connectedAt >= $0.startedAt } ?? false
      if kind == .agy, let source {
        recordAgyOptions(
          reported, model: model, source: source, at: connectedAt,
          recommended: updatesFetched ? fetch?.choices[model]?.recommended : nil)
      }
      let options =
        known.isFetched && (kind == .agy || !updatesFetched)
        ? known.options.fillingDetails(from: reported) : reported
      let updated = HarnessEffortCandidates(
        options: options, recommended: known.recommended, isFetched: known.isFetched)
      if let index, let previous = fetch?.choices[model] {
        fetches[kind]?[index].choices[model] = HarnessEffortCandidates(
          options: kind == .agy || !updatesFetched
            ? previous.options.fillingDetails(from: reported) : reported,
          recommended: previous.recommended, isFetched: true)
      }
      save([model: updated], for: kind)
      for receive in observers.values { receive(kind, source, model) }
    }
  }

  private func recordAgyOptions(
    _ options: [HarnessEffortOption], model: String, source: HarnessProbeSource,
    at timestamp: ContinuousClock.Instant, recommended: String?
  ) {
    var reports = agyReports[model] ?? []
    let index = reports.firstIndex { $0.source.hasSameTarget(as: source) }
    if let index, reports[index].timestamp > timestamp {
      let previous = reports[index]
      guard let known = previous.candidates else { return }
      reports[index] = Report(
        source: source, timestamp: previous.timestamp,
        candidates: .init(
          options: known.options.fillingDetails(from: options),
          recommended: known.recommended))
    } else {
      if let index { reports.remove(at: index) }
      let choices =
        options.isEmpty ? nil : HarnessEffortCandidates(options: options, recommended: recommended)
      reports.append(Report(source: source, timestamp: timestamp, candidates: choices))
    }
    agyReports[model] = reports
  }

  @discardableResult
  func recordFetched(
    _ fetched: [String: HarnessEffortCandidates], for kind: HarnessAgentKind,
    startedAt: ContinuousClock.Instant, source: HarnessProbeSource? = nil
  ) -> [String: HarnessEffortCandidates] {
    if kind == .agy {
      for model in fetched.keys {
        if let source {
          recordAgyOptions([], model: model, source: source, at: startedAt, recommended: nil)
        } else {
          agyReports[model] = nil
        }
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
      guard kind == .agy, let source, let other = previous.source else { return true }
      return source.hasSameTarget(as: other)
    }
    fetches[kind, default: []].insert(
      .init(startedAt: startedAt, source: source, choices: confirmed), at: 0)
    save(unfetchedCandidates(of: kind).merging(confirmed) { $1 }, for: kind)
    for receive in observers.values { receive(kind, source, nil) }
    return confirmed
  }

  func markUnfetched(
    for kind: HarnessAgentKind, scope: HarnessAdapterInvalidationScope = .all
  ) {
    if kind == .agy, scope == .all || scope == .installation {
      agyReports.removeAll()
      openingEfforts.removeAll()
    }
    if case .workspace(let id, _, _) = scope {
      let latest = fetches[kind]?.first?.source
      fetches[kind]?.removeAll { $0.source == nil || $0.source?.workspaceId == id }
      if let latest, latest.workspaceId != id { return }
    } else {
      fetches[kind] = nil
    }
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
