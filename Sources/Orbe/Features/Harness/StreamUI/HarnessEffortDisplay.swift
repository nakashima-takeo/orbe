import Foundation

enum HarnessEffortDisplay: Equatable, Sendable {
  case value(String)
  case nextTurn(String)
  case unset

  func label(_ localization: LocalizationStore) -> String {
    switch self {
    case .value(let value): value
    case .nextTurn(let value): localization.format(.harnessStatusNextTurn, value)
    case .unset: localization.string(.harnessStatusEffortUnset)
    }
  }
}

extension HarnessDraftPresentation {
  @MainActor
  func effort(from source: HarnessDefaultEffortSource) -> HarnessEffortDisplay? {
    guard let activeKind, let activeModel else { return nil }
    let isChosen = effort?.kind == activeKind && effort?.model == activeModel
    return source.effort(
      kind: activeKind, model: activeModel, chosen: isChosen ? effort?.effort : nil)
  }
}

extension HarnessNextTurnModel {
  @MainActor
  func effort(from source: HarnessDefaultEffortSource) -> HarnessEffortDisplay? {
    selection.modelId.flatMap {
      source.effort(kind: selection.kind, model: $0, chosen: effort)
    }
  }
}

extension HarnessDefaultEffortSource {
  fileprivate func effort(
    kind: HarnessAgentKind, model: String, chosen: String?
  ) -> HarnessEffortDisplay? {
    guard let current = current(kind: kind, model: model) else { return nil }
    if let chosen { return .value(chosen) }
    return switch current {
    case .unset: .unset
    case .saved(let value): .value(value)
    }
  }
}
