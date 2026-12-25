import Foundation
import Observation

/// 起動時に優先順の次候補へフォールバックする使用率のしきい値（`100` は上限到達時のみ）。
enum HarnessFallbackThreshold: Int, CaseIterable, Equatable, Sendable {
  case limitOnly = 100
  case percent95 = 95
  case percent90 = 90
  case percent85 = 85

  static let defaultValue: Self = .limitOnly

  /// 設定パレットでの循環順（100% → 95% → 90% → 85% → 100%）。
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

/// 定額枠の上限到達後に従量課金枠を使うかの方針。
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

/// フォールバック優先順の 1 要素（具体的な CLI とモデルの組。モデルは非空必須）。
struct HarnessFallbackCandidate: Equatable, Hashable, Sendable {
  let kind: HarnessAgentKind
  let model: String

  static let maxChainCount = 64
}

/// フォールバック優先順・役割優先順の保存先。
enum HarnessFallbackScope: Equatable, Hashable, Sendable {
  case global
  case workspace(UUID)
}

/// 優先順の由来。
enum HarnessFallbackPrioritySource: Equatable, Sendable {
  case workspaceOverride(UUID)
  case global
  /// 役割専用の優先順が無く、全体のフォールバック優先順を使う。
  case inheritedGlobalFallback
  case unset
}

/// 全体のフォールバック優先順の解決結果。
struct HarnessResolvedFallbackPriority: Equatable, Sendable {
  let effective: [HarnessFallbackCandidate]
  let source: HarnessFallbackPrioritySource
  let globalChain: [HarnessFallbackCandidate]
  /// `nil` はグローバル継承、空配列は空の上書き。
  let workspaceOverride: [HarnessFallbackCandidate]?

  static let unset = HarnessResolvedFallbackPriority(
    effective: [], source: .unset, globalChain: [], workspaceOverride: nil)
}

/// 役割のフォールバック優先順の解決結果。
struct HarnessResolvedRoleFallbackPriority: Equatable, Sendable {
  let effectiveChain: [HarnessFallbackCandidate]
  let source: HarnessFallbackPrioritySource
  let globalRoleChain: [HarnessFallbackCandidate]
  /// `nil` は未上書き、空配列は空の上書き（全体のフォールバック優先順を使う）。
  let workspaceRoleOverride: [HarnessFallbackCandidate]?

  /// 役割専用の優先順から解決したか（空なら全体順の継承または呼び出し元の継承）。
  var isRoleSpecific: Bool {
    switch source {
    case .workspaceOverride, .global: true
    case .inheritedGlobalFallback, .unset: false
    }
  }
}

/// 定額プール単位の温存状態の主キー。SQLite の `BINARY` 主キー照合と一致させるため、等価性とハッシュを
/// 生 UTF-8 バイト列で定義する。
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

  /// 非空・前後空白なし・最大 128 スカラー・制御文字や不可視文字なし・従量課金枠 ID ではない。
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

/// 直近に手動で選んだ CLI とモデル（`model == nil` は CLI 既定）。
struct HarnessManualSelection: Equatable, Sendable {
  let kind: HarnessAgentKind
  let model: String?
}

/// フォールバックの判定材料が変わった理由。
enum HarnessFallbackPolicyChangeReason: Equatable, Sendable {
  case config(HarnessConfigChangeKind)
  case usage(HarnessAgentKind)
  case settings
  /// アダプタが使えるかどうか、または起動するアダプタが変わった CLI。
  case adapterConfiguration(Set<HarnessAgentKind>)
}

/// フッター帯・Usage・`⌘M`・設定パレットが 1 つだけ購読する、フォールバック判定材料の変更リビジョン。
@MainActor
@Observable
final class HarnessFallbackPolicySignals {
  private(set) var revision: UInt64 = 0

  func bump() { revision &+= 1 }
}
