import Foundation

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

  func pruneDisconnectedExpired() {
    for kind in Array(fetches.keys) {
      fetches[kind]?.removeAll { entry in
        entry.validity.isEmpty && !(entry.source.map(hasConnectedSession) ?? false)
      }
      if fetches[kind]?.isEmpty == true { fetches[kind] = nil }
    }
    for kind in Array(reports.keys) {
      guard var byModel = reports[kind] else { continue }
      for model in Array(byModel.keys) {
        byModel[model]?.removeAll { entry in
          entry.validity.isEmpty && !(entry.source.map(hasConnectedSession) ?? false)
        }
        if byModel[model]?.isEmpty == true { byModel[model] = nil }
      }
      reports[kind] = byModel.isEmpty ? nil : byModel
    }
    openingEfforts.removeAll { entry in
      entry.validity.isEmpty && !hasConnectedSession(entry.source)
    }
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
    list.removeAll { entry in
      guard entry[keyPath: validity].isEmpty else { return false }
      return !(source(entry).map(hasConnectedSession) ?? false)
    }
  }

  private func markInstallationUnfetched(for kind: HarnessAgentKind) {
    if var list = fetches[kind] {
      expire(
        &list, scope: .installation, commands: .matching(nil), source: \.source,
        validity: \.validity)
      fetches[kind] = list.isEmpty ? nil : list
    }
    if var byModel = reports[kind] {
      for model in Array(byModel.keys) {
        guard var list = byModel[model] else { continue }
        expire(
          &list, scope: .installation, commands: .matching(nil), source: \.source,
          validity: \.validity)
        byModel[model] = list.isEmpty ? nil : list
      }
      reports[kind] = byModel.isEmpty ? nil : byModel
    }
    if kind == .agy {
      openingEfforts.removeAll { $0.source.customAdapterCommand == nil }
    }
  }
}
