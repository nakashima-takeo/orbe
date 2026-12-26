import Foundation

struct HarnessModelPopoverRow: Identifiable, Equatable {
  enum Action: Equatable {
    case confirmCurrent
    case select(HarnessModelTargetSelection)
    case openSettings(HarnessAgentKind)
  }

  enum Style: Equatable {
    case model
    case phrase
    case setup
    case info
    case error
  }

  enum TrailingTone: Equatable {
    case normal
    case danger
    case muted
  }

  let id: String
  let kind: HarnessAgentKind
  let style: Style
  let label: String
  let trailing: String?
  let isCurrent: Bool
  let action: Action?
  let isEnabled: Bool
  let isAutoSelectable: Bool
  var isUnavailable = false
  var trailingTone: TrailingTone = .normal
  var candidateModel: String?

  var dimsAsDisabled: Bool { !isEnabled && style != .error }
}

struct HarnessModelPopoverGroup: Identifiable, Equatable {
  let id: String
  let pool: HarnessQuotaPool?
  var isPoolReserved = false
  let rows: [HarnessModelPopoverRow]
}

struct HarnessModelPopoverSection: Identifiable, Equatable {
  enum HeaderFetchAction: Equatable {
    case fetch
    case refetch
  }

  let kind: HarnessAgentKind
  let blockReason: String?
  let headerPool: HarnessQuotaPool?
  var isHeaderPoolReserved = false
  let headerFetchAction: HeaderFetchAction?
  let isFetching: Bool
  let groups: [HarnessModelPopoverGroup]

  var id: HarnessAgentKind { kind }
  var rows: [HarnessModelPopoverRow] { groups.flatMap(\.rows) }
}

struct HarnessModelPopoverContent: Equatable {
  let sections: [HarnessModelPopoverSection]
  let emptyMessage: String?
  var threshold = HarnessFallbackThreshold.defaultValue

  var rows: [HarnessModelPopoverRow] { sections.flatMap(\.rows) }
}
