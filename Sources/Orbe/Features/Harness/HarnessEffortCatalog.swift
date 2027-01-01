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
  }

  private(set) var candidates: [HarnessAgentKind: [String: HarnessEffortCandidates]]
  private var openingEfforts: [(source: HarnessProbeSource, value: String)] = []
  private var lastFetches: [HarnessAgentKind: Fetch] = [:]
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
    guard let known = candidates[source.kind]?[model] else { return nil }
    if !known.isFetched, source.kind != .agy { return known }
    guard known.isFetched, lastFetches[source.kind] != nil,
      hasSameTargetAsLastFetch(source, of: source.kind)
    else { return nil }
    return known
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
    guard lastFetches[source.kind] != nil, hasSameTargetAsLastFetch(source, of: source.kind) else {
      return nil
    }
    return candidates[source.kind]?.filter(\.value.isFetched) ?? [:]
  }

  private func hasSameTargetAsLastFetch(
    _ source: HarnessProbeSource?, of kind: HarnessAgentKind
  ) -> Bool {
    guard let source, let fetched = lastFetches[kind]?.source else { return true }
    return source.hasSameTarget(as: fetched)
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
      let isOlderThanFetch = lastFetches[kind].map { connectedAt < $0.startedAt } ?? false
      let updatesFetched = !isOlderThanFetch && hasSameTargetAsLastFetch(source, of: kind)
      if kind == .agy, let source {
        recordAgyOptions(
          reported, model: model, source: source, at: connectedAt,
          recommended: updatesFetched ? known.recommended : nil)
      }
      let options =
        known.isFetched && (kind == .agy || !updatesFetched)
        ? known.options.fillingDetails(from: reported) : reported
      let updated = HarnessEffortCandidates(
        options: options, recommended: known.recommended, isFetched: known.isFetched)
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
    lastFetches[kind] = Fetch(startedAt: startedAt, source: source)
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
    if case .workspace(let id, _, _) = scope, let source = lastFetches[kind]?.source,
      source.workspaceId != id
    {
      return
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
