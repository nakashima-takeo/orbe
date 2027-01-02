import Foundation

extension HarnessEffortCatalog {
  private struct ReportUpdate {
    let options: [HarnessEffortOption]
    let kind: HarnessAgentKind
    let model: String
    let source: HarnessProbeSource?
    let timestamp: ContinuousClock.Instant
    let validity: HarnessCacheValidityScope
    let recommended: String?
    let preservesEmpty: Bool
  }

  func record(_ observation: HarnessEffortObservation) {
    switch observation {
    case .opened(let source, let effort, let validity):
      recordOpened(source: source, effort: effort, validity: validity)
    case .reported(let kind, let model, let effort, let connectedAt, let source, let validity):
      guard HarnessIdentifier.isValidModelName(model) else { return }
      let reported = effort?.selectableOptions(for: kind) ?? []
      let fetchIndices = matchingFetchIndices(kind: kind, source: source, validity: validity)
      let latestFetch = fetchIndices.compactMap { fetches[kind]?[$0] }
        .max { $0.startedAt < $1.startedAt }
      let updatesFetched = latestFetch.map { connectedAt >= $0.startedAt } ?? false
      let isLatest = recordReport(
        .init(
          options: reported, kind: kind, model: model, source: source, timestamp: connectedAt,
          validity: validity,
          recommended: updatesFetched ? latestFetch?.choices[model]?.recommended : nil,
          preservesEmpty: kind != .agy))
      for index in fetchIndices {
        guard let current = fetches[kind]?[index], let previous = current.choices[model] else {
          continue
        }
        let updatesCurrent = connectedAt >= current.startedAt
        let nextOptions =
          kind == .agy || !updatesCurrent || !isLatest
          ? previous.options.fillingDetails(from: reported)
          : reported.fillingDetails(from: previous.options)
        fetches[kind]?[index].choices[model] = HarnessEffortCandidates(
          options: nextOptions, recommended: previous.recommended, isFetched: true)
      }
      revision &+= 1
      for receive in observers.values { receive(kind, source, model) }
    }
  }

  private func recordOpened(
    source: HarnessProbeSource, effort: String?, validity: HarnessCacheValidityScope
  ) {
    guard source.kind == .agy else { return }
    if validity.isEmpty {
      guard hasConnectedSession(source) else { return }
      openingEfforts.removeAll { $0.source.hasSameTarget(as: source) && $0.validity.isEmpty }
      if let effort {
        openingEfforts.insert(.init(source: source, validity: .only([]), value: effort), at: 0)
      }
    } else {
      for index in openingEfforts.indices
      where openingEfforts[index].source.hasSameTarget(as: source)
        && !openingEfforts[index].validity.isEmpty
      {
        openingEfforts[index].validity = openingEfforts[index].validity.subtracting(validity)
      }
      openingEfforts.removeAll { entry in
        entry.source.hasSameTarget(as: source) && entry.validity.isEmpty
          && !hasConnectedSession(entry.source)
      }
      if let effort {
        openingEfforts.insert(.init(source: source, validity: validity, value: effort), at: 0)
      }
    }
    revision &+= 1
  }

  private func matchingFetchIndices(
    kind: HarnessAgentKind, source: HarnessProbeSource?, validity: HarnessCacheValidityScope
  ) -> [Int] {
    guard let list = fetches[kind] else { return [] }
    return list.indices.filter { index in
      guard let source else { return true }
      let fetch = list[index]
      guard fetch.matchesTarget(source) else { return false }
      return validity.isEmpty ? fetch.validity.isEmpty : fetch.validity.intersects(validity)
    }
  }

  @discardableResult
  private func recordReport(_ update: ReportUpdate) -> Bool {
    if update.validity.isEmpty {
      return recordConnectedOnlyReport(update)
    }
    var list = reports[update.kind]?[update.model] ?? []
    var remainingValidity = update.validity
    for index in list.indices
    where list[index].matchesSameSource(update.source) && list[index].timestamp > update.timestamp {
      let existing = list[index]
      if !existing.validity.isEmpty {
        remainingValidity = remainingValidity.subtracting(existing.validity)
      }
      let overlaps = existing.validity.isEmpty || existing.validity.intersects(update.validity)
      if overlaps, let known = existing.candidates {
        list[index] = Report(
          source: existing.source, timestamp: existing.timestamp, validity: existing.validity,
          candidates: .init(
            options: known.options.fillingDetails(from: update.options),
            recommended: known.recommended))
      }
    }
    guard !remainingValidity.isEmpty else {
      reports[update.kind, default: [:]][update.model] = list
      return false
    }
    var previousOptions: [HarnessEffortOption] = []
    var nextList: [Report] = []
    nextList.reserveCapacity(list.count + 1)
    for var existing in list {
      guard existing.matchesSameSource(update.source), existing.timestamp <= update.timestamp,
        !existing.validity.isEmpty
      else {
        nextList.append(existing)
        continue
      }
      if previousOptions.isEmpty, existing.validity.intersects(remainingValidity),
        let knownOptions = existing.candidates?.options
      {
        previousOptions = knownOptions
      }
      existing.validity = existing.validity.subtracting(remainingValidity)
      if !existing.validity.isEmpty {
        nextList.append(existing)
      }
    }
    let choices =
      update.options.isEmpty && !update.preservesEmpty
      ? nil
      : HarnessEffortCandidates(
        options: update.options.fillingDetails(from: previousOptions),
        recommended: update.recommended)
    nextList.insert(
      Report(
        source: update.source, timestamp: update.timestamp, validity: remainingValidity,
        candidates: choices),
      at: 0)
    reports[update.kind, default: [:]][update.model] = nextList
    return true
  }

  private func recordConnectedOnlyReport(_ update: ReportUpdate) -> Bool {
    guard update.source.map(hasConnectedSession) == true else { return false }
    var list = reports[update.kind]?[update.model] ?? []
    let index = list.firstIndex { $0.matchesSameSource(update.source) && $0.validity.isEmpty }
    if let index, list[index].timestamp > update.timestamp {
      let existing = list[index]
      if let known = existing.candidates {
        list[index] = Report(
          source: existing.source, timestamp: existing.timestamp, validity: .only([]),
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
    list.insert(
      Report(
        source: update.source, timestamp: update.timestamp, validity: .only([]),
        candidates: choices),
      at: 0)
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
      source.map { previous.matches($0) } ?? (previous.source == nil)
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
    var remainingValidity = validity
    if let source {
      for existing in fetches[kind] ?? []
      where existing.source.map({ source.hasSameTarget(as: $0) }) == true
        && existing.startedAt > startedAt && !existing.validity.isEmpty
      {
        remainingValidity = remainingValidity.subtracting(existing.validity)
      }
    }
    if kind != .agy {
      for model in fetched.keys {
        if let source {
          if !remainingValidity.isEmpty {
            recordReport(
              .init(
                options: [], kind: kind, model: model, source: source, timestamp: startedAt,
                validity: remainingValidity, recommended: nil, preservesEmpty: false))
          }
        } else {
          reports[kind]?[model] = nil
        }
      }
    }
    storeFetched(
      confirmed, for: kind, startedAt: startedAt, source: source, validity: remainingValidity)
    revision &+= 1
    for receive in observers.values { receive(kind, source, nil) }
    return confirmed
  }

  private func storeFetched(
    _ confirmed: [String: HarnessEffortCandidates], for kind: HarnessAgentKind,
    startedAt: ContinuousClock.Instant, source: HarnessProbeSource?,
    validity: HarnessCacheValidityScope
  ) {
    guard let source else {
      fetches[kind] = [
        .init(startedAt: startedAt, source: nil, validity: validity, choices: confirmed)
      ]
      return
    }
    guard !validity.isEmpty else { return }
    var nextList: [Fetch] = []
    for var existing in fetches[kind] ?? [] {
      guard existing.source.map({ source.hasSameTarget(as: $0) }) == true,
        existing.startedAt <= startedAt
      else {
        nextList.append(existing)
        continue
      }
      guard !existing.validity.isEmpty else { continue }
      existing.validity = existing.validity.subtracting(validity)
      if !existing.validity.isEmpty { nextList.append(existing) }
    }
    nextList.insert(
      .init(startedAt: startedAt, source: source, validity: validity, choices: confirmed), at: 0)
    fetches[kind] = nextList
  }
}
