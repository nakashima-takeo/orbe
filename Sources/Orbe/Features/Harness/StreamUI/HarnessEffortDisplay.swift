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
    guard let activeKind, let activeModel,
      let current = source.current(kind: activeKind, model: activeModel)
    else { return nil }
    if let effort, effort.kind == activeKind, effort.model == activeModel {
      return .value(effort.effort)
    }
    return switch current {
    case .unset: .unset
    case .saved(let value): .value(value)
    }
  }
}
