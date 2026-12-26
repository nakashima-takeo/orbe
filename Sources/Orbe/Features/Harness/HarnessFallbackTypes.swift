import Foundation
import Observation

enum HarnessFallbackThreshold: Int, CaseIterable, Equatable, Sendable {
  case limitOnly = 100
  case percent95 = 95
  case percent90 = 90
  case percent85 = 85

  static let defaultValue: Self = .limitOnly

  var nextCycled: Self {
    let all = Self.allCases
    let index = all.firstIndex(of: self) ?? 0
    return all[(index + 1) % all.count]
  }
}

extension HarnessFallbackThreshold {
  func label(_ store: LocalizationStore) -> String {
    self == .limitOnly
      ? store.string(.settingsHarnessFallbackLimitOnly) : "\(rawValue)%"
  }
}

extension HarnessFallbackThreshold: SettingConvertible {
  init?(settingValue: SettingValue) {
    guard case .int(let raw) = settingValue, let value = Self(rawValue: raw) else { return nil }
    self = value
  }

  var settingValue: SettingValue { .int(rawValue) }
}

enum HarnessOveragePolicy: String, CaseIterable, Equatable, Sendable {
  case never
  case afterPlan = "after-plan"

  static let defaultValue: Self = .never
}

extension HarnessOveragePolicy {
  var labelKey: L10nKey {
    switch self {
    case .never: .settingsHarnessFallbackOverageNever
    case .afterPlan: .settingsHarnessFallbackOverageAfterPlan
    }
  }

  var toggled: Self { self == .never ? .afterPlan : .never }
}

extension HarnessOveragePolicy: SettingConvertible {
  init?(settingValue: SettingValue) {
    guard case .string(let raw) = settingValue, let value = Self(rawValue: raw) else { return nil }
    self = value
  }

  var settingValue: SettingValue { .string(rawValue) }
}

struct HarnessFallbackCandidate: Equatable, Hashable, Sendable {
  let kind: HarnessAgentKind
  let model: String

  static let maxChainCount = 64
}

enum HarnessFallbackScope: Equatable, Hashable, Sendable {
  case global
  case workspace(UUID)
}

enum HarnessFallbackPrioritySource: Equatable, Sendable {
  case workspaceOverride(UUID)
  case global
  case inheritedGlobalFallback
  case unset
}

struct HarnessResolvedFallbackPriority: Equatable, Sendable {
  let effective: [HarnessFallbackCandidate]
  let source: HarnessFallbackPrioritySource
  let globalChain: [HarnessFallbackCandidate]
  let workspaceOverride: [HarnessFallbackCandidate]?

  static let unset = HarnessResolvedFallbackPriority(
    effective: [], source: .unset, globalChain: [], workspaceOverride: nil)
}

struct HarnessResolvedRoleFallbackPriority: Equatable, Sendable {
  let effectiveChain: [HarnessFallbackCandidate]
  let source: HarnessFallbackPrioritySource
  let globalRoleChain: [HarnessFallbackCandidate]
  let workspaceRoleOverride: [HarnessFallbackCandidate]?

  var isRoleSpecific: Bool {
    switch source {
    case .workspaceOverride, .global: true
    case .inheritedGlobalFallback, .unset: false
    }
  }
}

struct HarnessQuotaPoolKey: Equatable, Hashable, Sendable {
  let kind: HarnessAgentKind
  let poolId: String

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.kind == rhs.kind && lhs.poolId.utf8.elementsEqual(rhs.poolId.utf8)
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(kind)
    hasher.combine(poolId.utf8.count)
    for byte in poolId.utf8 {
      hasher.combine(byte)
    }
  }

  static let maxPoolIdScalars = 128

  static func isValidPoolId(_ value: String) -> Bool {
    let scalars = value.unicodeScalars
    guard !scalars.isEmpty, scalars.count <= maxPoolIdScalars,
      value.trimmingCharacters(in: .whitespacesAndNewlines) == value
    else { return false }
    let overagePoolIds = [HarnessOverageQuota.claudePoolId, HarnessOverageQuota.codexPoolId]
    guard !overagePoolIds.contains(value) else { return false }
    return !scalars.contains { scalar in
      scalar.properties.generalCategory == .control
        || scalar.properties.generalCategory == .format
        || (scalar.properties.isWhitespace && scalar != " ")
    }
  }
}

struct HarnessManualSelection: Equatable, Sendable {
  let kind: HarnessAgentKind
  let model: String?
}

enum HarnessFallbackPolicyChangeReason: Equatable, Sendable {
  case config(HarnessConfigChangeKind)
  case usage(HarnessAgentKind)
  case settings
  case adapterConfiguration(Set<HarnessAgentKind>)
  case modelOptions(HarnessAgentKind)
}

@MainActor
@Observable
final class HarnessFallbackPolicySignals {
  private(set) var revision: UInt64 = 0

  func bump() { revision &+= 1 }
}
