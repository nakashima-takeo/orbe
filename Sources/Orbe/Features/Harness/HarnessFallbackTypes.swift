import Foundation
import Observation

enum HarnessFallbackThreshold: Int, CaseIterable, Equatable, Sendable {
  case limitOnly = 100
  case percent95 = 95
  case percent90 = 90
  case percent85 = 85

  static let defaultValue: Self = .limitOnly
  static let minimum: Self = allCases.min { $0.rawValue < $1.rawValue } ?? .limitOnly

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

struct HarnessFallbackCandidateKey: Equatable, Hashable, Sendable {
  let kind: HarnessAgentKind
  let model: String
}

struct HarnessFallbackCandidate: Equatable, Sendable {
  let kind: HarnessAgentKind
  let model: String
  let note: String?

  static let maxChainCount = 64
  static let maxNoteScalars = TextSanitizer.defaultTitleLimit

  init(kind: HarnessAgentKind, model: String, note: String? = nil) {
    self.kind = kind
    self.model = model
    self.note = note
  }

  var key: HarnessFallbackCandidateKey { HarnessFallbackCandidateKey(kind: kind, model: model) }
}

extension HarnessFallbackCandidate {
  enum NoteValidationError: Error, LocalizedError, Equatable, Sendable {
    case containsNewline
    case containsForbiddenCharacter
    case tooLong(maxScalars: Int)

    var errorDescription: String? {
      switch self {
      case .containsNewline: "用途メモに改行は使用できません。"
      case .containsForbiddenCharacter: "用途メモに制御文字や不可視文字は使用できません。"
      case .tooLong(let maxScalars): "用途メモは \(maxScalars) 文字以内で指定してください。"
      }
    }
  }

  static func normalizeNote(_ raw: String) -> Result<String?, NoteValidationError> {
    for scalar in raw.unicodeScalars {
      if isNewline(scalar) { return .failure(.containsNewline) }
      if scalar.properties.generalCategory == .control
        || TextSanitizer.isDocumentHiddenScalar(scalar)
      {
        return .failure(.containsForbiddenCharacter)
      }
    }
    let trimmed = HarnessInstructionText.trimUnicodeWhitespace(raw)
    guard !trimmed.isEmpty else { return .success(nil) }
    guard trimmed.unicodeScalars.count <= maxNoteScalars else {
      return .failure(.tooLong(maxScalars: maxNoteScalars))
    }
    return .success(trimmed)
  }

  static func isValidStoredNote(_ note: String) -> Bool {
    normalizeNote(note) == .success(note)
  }

  private static func isNewline(_ scalar: UnicodeScalar) -> Bool {
    switch scalar.value {
    case 0x0A, 0x0D, 0x85, 0x2028, 0x2029: true
    default: false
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
  case usage(HarnessAgentKind, isManual: Bool = false)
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
