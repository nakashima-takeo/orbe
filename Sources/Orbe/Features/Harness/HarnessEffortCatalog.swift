import Foundation
import Observation

@MainActor
@Observable
final class HarnessEffortCatalog {
  fileprivate struct OpeningEffort {
    let source: HarnessProbeSource
    var validity: HarnessCacheValidityScope = .all
    let value: String

    func matches(_ target: HarnessProbeSource) -> Bool {
      source.hasSameTarget(as: target) && validity.contains(target.workspaceId)
    }
  }

  fileprivate struct Report {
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

  fileprivate struct Fetch {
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

  fileprivate(set) var revision: UInt64 = 0
  fileprivate var openingEfforts: [OpeningEffort] = []
  fileprivate var fetches: [HarnessAgentKind: [Fetch]] = [:]
  fileprivate var reports: [HarnessAgentKind: [String: [Report]]] = [:]
  @ObservationIgnored fileprivate var observers:
    [UUID: (HarnessAgentKind, HarnessProbeSource?, String?) -> Void] = [:]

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
    reports[source.kind]?[model]?.first { $0.matches(source) }?.candidates
  }

  private func connectedReportedCandidates(
    for source: HarnessProbeSource, model: String
  ) -> HarnessEffortCandidates? {
    reports[source.kind]?[model]?.first { $0.matchesTarget(source) }?.candidates
  }

  func openingEffort(for source: HarnessProbeSource) -> String? {
    openingEfforts.first { $0.matches(source) }?.value
  }

  func record(_ observation: HarnessEffortObservation) {
    switch observation {
    case .opened(let source, let effort):
      guard source.kind == .agy else { return }
      openingEfforts.removeAll { $0.source.hasSameTarget(as: source) }
      if let effort { openingEfforts.append(.init(source: source, value: effort)) }
      revision &+= 1
    case .reported(let kind, let model, let effort, let connectedAt, let source):
      guard HarnessIdentifier.isValidModelName(model) else { return }
      let reported = effort?.selectableOptions(for: kind) ?? []
      let index = fetches[kind]?.firstIndex { fetch in
        guard let source else { return true }
        return fetch.matchesTarget(source)
      }
      let fetch = index.flatMap { fetches[kind]?[$0] }
      let updatesFetched = fetch.map { connectedAt >= $0.startedAt } ?? false
      let isLatest = recordReport(
        .init(
          options: reported, kind: kind, model: model, source: source, timestamp: connectedAt,
          recommended: updatesFetched ? fetch?.choices[model]?.recommended : nil,
          preservesEmpty: kind != .agy))
      if let index, let previous = fetch?.choices[model] {
        let nextOptions =
          kind == .agy || !updatesFetched || !isLatest
          ? previous.options.fillingDetails(from: reported)
          : reported.fillingDetails(from: previous.options)
        fetches[kind]?[index].choices[model] = HarnessEffortCandidates(
          options: nextOptions, recommended: previous.recommended, isFetched: true)
      }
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

  @discardableResult
  private func recordReport(_ update: ReportUpdate) -> Bool {
    var list = reports[update.kind]?[update.model] ?? []
    let index = list.firstIndex { $0.matchesSameSource(update.source) }
    if let index, list[index].timestamp > update.timestamp {
      let previous = list[index]
      if let known = previous.candidates {
        list[index] = Report(
          source: update.source, timestamp: previous.timestamp, validity: previous.validity,
          candidates: .init(
            options: known.options.fillingDetails(from: update.options),
            recommended: known.recommended))
        reports[update.kind, default: [:]][update.model] = list
      }
      return false
    }
    let previousOptions = index.flatMap { list[$0].candidates?.options } ?? []
    if let index { list.remove(at: index) }
    let choices =
      update.options.isEmpty && !update.preservesEmpty
      ? nil
      : HarnessEffortCandidates(
        options: update.options.fillingDetails(from: previousOptions),
        recommended: update.recommended)
    list.append(Report(source: update.source, timestamp: update.timestamp, candidates: choices))
    reports[update.kind, default: [:]][update.model] = list
    return true
  }

  @discardableResult
  func recordFetched(
    _ fetched: [String: HarnessEffortCandidates], for kind: HarnessAgentKind,
    startedAt: ContinuousClock.Instant, source: HarnessProbeSource? = nil,
    validity: HarnessCacheValidityScope = .all
  ) -> [String: HarnessEffortCandidates] {
    let previousFetch = fetches[kind]?.first { previous in
      guard let source, let other = previous.source else { return true }
      return source.hasSameTarget(as: other)
    }
    var confirmed: [String: HarnessEffortCandidates] = [:]
    for (model, latest) in fetched {
      let reported =
        reports[kind]?[model]?.first { entry in
          source.map { entry.matches($0) } ?? (entry.source == nil)
        }?.candidates?.options ?? []
      let previous = previousFetch?.choices[model]?.options ?? []
      let merged = latest.options
        .fillingDetails(from: reported)
        .fillingDetails(from: previous)
      confirmed[model] = HarnessEffortCandidates(
        options: merged, recommended: latest.recommended, isFetched: true)
    }
    if kind != .agy {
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
    }
    fetches[kind, default: []].removeAll { previous in
      guard let source, let other = previous.source else { return true }
      return source.hasSameTarget(as: other)
    }
    fetches[kind, default: []].insert(
      .init(startedAt: startedAt, source: source, validity: validity, choices: confirmed), at: 0)
    revision &+= 1
    for receive in observers.values { receive(kind, source, nil) }
    return confirmed
  }
}

extension HarnessEffortCatalog {
  func markUnfetched(
    for kind: HarnessAgentKind, scope: HarnessAdapterInvalidationScope = .all
  ) {
    switch scope {
    case .all:
      reports[kind] = nil
      if kind == .agy { openingEfforts.removeAll() }
      fetches[kind] = nil
    case .installation:
      markInstallationUnfetched(for: kind)
    case .globalCommand(_, _, _, let commands), .workspace(_, _, let commands):
      expireScoped(for: kind, scope: scope, commands: commands)
    }
    revision &+= 1
    for receive in observers.values { receive(kind, nil, nil) }
  }

  private func expireScoped(
    for kind: HarnessAgentKind,
    scope: HarnessAdapterInvalidationScope,
    commands: HarnessAdapterInvalidationScope.Commands
  ) {
    if var list = fetches[kind] {
      expire(&list, scope: scope, commands: commands, source: \.source, validity: \.validity)
      fetches[kind] = list.isEmpty ? nil : list
    }
    if var byModel = reports[kind] {
      for model in Array(byModel.keys) {
        guard var list = byModel[model] else { continue }
        expire(&list, scope: scope, commands: commands, source: \.source, validity: \.validity)
        byModel[model] = list.isEmpty ? nil : list
      }
      reports[kind] = byModel.isEmpty ? nil : byModel
    }
    if kind == .agy {
      expire(
        &openingEfforts, scope: scope, commands: commands,
        source: { Optional($0.source) }, validity: \.validity)
    }
  }

  private func expire<Entry>(
    _ list: inout [Entry],
    scope: HarnessAdapterInvalidationScope,
    commands: HarnessAdapterInvalidationScope.Commands,
    source: (Entry) -> HarnessProbeSource?,
    validity: WritableKeyPath<Entry, HarnessCacheValidityScope>
  ) {
    list.removeAll { source($0) == nil }
    for index in list.indices {
      guard let entrySource = source(list[index]),
        commands.includes(entrySource.customAdapterCommand)
      else { continue }
      list[index][keyPath: validity].expire(for: scope)
    }
    list.removeAll { $0[keyPath: validity].isEmpty }
  }

  private func markInstallationUnfetched(for kind: HarnessAgentKind) {
    if var byModel = reports[kind] {
      for model in Array(byModel.keys) {
        byModel[model]?.removeAll { $0.source == nil || $0.source?.customAdapterCommand == nil }
        if byModel[model]?.isEmpty == true { byModel[model] = nil }
      }
      reports[kind] = byModel.isEmpty ? nil : byModel
    }
    if kind == .agy {
      openingEfforts.removeAll { $0.source.customAdapterCommand == nil }
    }
    if var list = fetches[kind] {
      list.removeAll { $0.source == nil || $0.source?.customAdapterCommand == nil }
      fetches[kind] = list.isEmpty ? nil : list
    }
  }
}
