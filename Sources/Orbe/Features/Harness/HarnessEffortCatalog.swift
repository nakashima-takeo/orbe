import Foundation
import Observation

@MainActor
@Observable
final class HarnessEffortCatalog {
  struct OpeningEffort {
    let source: HarnessProbeSource
    var validity: HarnessCacheValidityScope = .all
    let value: String

    func matches(_ target: HarnessProbeSource) -> Bool {
      source.hasSameTarget(as: target) && validity.contains(target.workspaceId)
    }
  }

  struct Report {
    let source: HarnessProbeSource?
    let timestamp: ContinuousClock.Instant
    var validity: HarnessCacheValidityScope = .all
    let candidates: HarnessEffortCandidates?

    func matchesSameSource(_ target: HarnessProbeSource?) -> Bool {
      guard let source, let target else { return source == nil && target == nil }
      return source.hasSameTarget(as: target)
    }

    func matches(_ target: HarnessProbeSource) -> Bool {
      guard let source else { return true }
      return source.hasSameTarget(as: target) && validity.contains(target.workspaceId)
    }

    func matchesTarget(_ target: HarnessProbeSource) -> Bool {
      source?.hasSameTarget(as: target) ?? true
    }
  }

  struct Fetch {
    let startedAt: ContinuousClock.Instant
    let source: HarnessProbeSource?
    var validity: HarnessCacheValidityScope = .all
    var choices: [String: HarnessEffortCandidates]

    func matches(_ target: HarnessProbeSource) -> Bool {
      guard let source else { return true }
      return source.hasSameTarget(as: target) && source.globalGeneration == target.globalGeneration
        && validity.contains(target.workspaceId)
    }

    func matchesTarget(_ target: HarnessProbeSource) -> Bool {
      source?.hasSameTarget(as: target) ?? true
    }
  }

  var revision: UInt64 = 0
  var openingEfforts: [OpeningEffort] = []
  var fetches: [HarnessAgentKind: [Fetch]] = [:]
  var reports: [HarnessAgentKind: [String: [Report]]] = [:]
  @ObservationIgnored var observers:
    [UUID: (HarnessAgentKind, HarnessProbeSource?, String?) -> Void] = [:]
  @ObservationIgnored var hasConnectedSession: @MainActor (HarnessProbeSource) -> Bool = { _ in
    false
  }

  init() {}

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
      if let choices = connectedReportedCandidates(for: source, model: model) {
        return choices
      }
      return connectedFetch(for: source)?[model]
    }
    if let fetched = connectedFetch(for: source)?[model] {
      return fetched
    }
    return connectedReportedCandidates(for: source, model: model)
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

  func openingEffort(for source: HarnessProbeSource) -> String? {
    openingEfforts.first { $0.matches(source) }?.value
  }

  private func currentFetch(for source: HarnessProbeSource) -> [String: HarnessEffortCandidates]? {
    fetches[source.kind]?.first { $0.matches(source) }?.choices
  }

  private func connectedFetch(
    for source: HarnessProbeSource
  ) -> [String: HarnessEffortCandidates]? {
    fetches[source.kind]?
      .filter { $0.matchesTarget(source) }
      .max { $0.startedAt < $1.startedAt }?
      .choices
  }

  private func reportedCandidates(
    for source: HarnessProbeSource, model: String
  ) -> HarnessEffortCandidates? {
    reports[source.kind]?[model]?.first { $0.matches(source) }?.candidates
  }

  private func connectedReportedCandidates(
    for source: HarnessProbeSource, model: String
  ) -> HarnessEffortCandidates? {
    reports[source.kind]?[model]?
      .filter { $0.matchesTarget(source) }
      .max { $0.timestamp < $1.timestamp }?
      .candidates
  }
}
