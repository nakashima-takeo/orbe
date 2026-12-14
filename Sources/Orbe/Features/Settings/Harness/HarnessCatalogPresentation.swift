import SwiftUI

/// スキル・役割カタログの個別エントリ状態バッジ分類。
enum HarnessCatalogEntryBadge: Equatable {
  case dbUnavailable
  case unreadable
  case invalid
  case changed
  case untrusted
  case activeOverriding
  case active
  case overridden
  case absentTrust

  private struct ClassificationInput {
    let isConfigAvailable: Bool
    let source: HarnessRoleSource
    let validity: HarnessEntryValidity
    let untrustedReason: HarnessUntrustedReason?
    let diagnostics: [HarnessCatalogDiagnostic]
    let canTrust: Bool
    let isActive: Bool
    let overrideStatus: HarnessOverrideStatus
  }

  static func classify(
    skill: HarnessSkillCatalogEntry, isConfigAvailable: Bool
  ) -> HarnessCatalogEntryBadge {
    classify(
      ClassificationInput(
        isConfigAvailable: isConfigAvailable,
        source: skill.source,
        validity: skill.validity,
        untrustedReason: skill.untrustedReason,
        diagnostics: skill.diagnostics,
        canTrust: skill.canTrust,
        isActive: skill.isActive,
        overrideStatus: skill.overrideStatus))
  }

  static func classify(
    role: HarnessRoleCatalogEntry, isConfigAvailable: Bool
  ) -> HarnessCatalogEntryBadge {
    classify(
      ClassificationInput(
        isConfigAvailable: isConfigAvailable,
        source: role.source,
        validity: role.validity,
        untrustedReason: role.untrustedReason,
        diagnostics: role.diagnostics,
        canTrust: role.canTrust,
        isActive: role.isActive,
        overrideStatus: role.overrideStatus))
  }

  private static func classify(_ input: ClassificationInput) -> HarnessCatalogEntryBadge {
    if !input.isConfigAvailable && input.source == .repository {
      return .dbUnavailable
    }
    if input.validity == .invalid || input.untrustedReason == .digestUnavailable {
      let isReadOnlyFailure =
        (!input.diagnostics.isEmpty
          && input.diagnostics.allSatisfy {
            $0.code == .permissionDenied || $0.code == .unreadable
          })
        || (input.untrustedReason == .digestUnavailable && input.diagnostics.isEmpty)
      return isReadOnlyFailure ? .unreadable : .invalid
    }
    if input.canTrust && input.untrustedReason == .digestChanged {
      return .changed
    }
    if input.canTrust {
      return .untrusted
    }
    if input.isActive && input.overrideStatus == .overridesUser {
      return .activeOverriding
    }
    if input.isActive {
      return .active
    }
    if input.overrideStatus == .overriddenByRepository {
      return .overridden
    }
    return input.source == .repository ? .untrusted : .invalid
  }

  var badgeLabelKey: L10nKey {
    switch self {
    case .dbUnavailable: .settingsHarnessCatDbUnavailShort
    case .unreadable: .settingsHarnessCatStatusUnreadable
    case .invalid: .settingsHarnessCatStatusInvalid
    case .changed: .settingsHarnessCatStatusChanged
    case .untrusted: .settingsHarnessCatStatusUntrusted
    case .activeOverriding: .settingsHarnessCatStatusOverriding
    case .active: .settingsHarnessCatStatusActive
    case .overridden: .settingsHarnessCatStatusOverridden
    case .absentTrust: .settingsHarnessCatStatusAbsent
    }
  }

  var listStatusKey: L10nKey {
    self == .activeOverriding ? .settingsHarnessCatStatusActive : badgeLabelKey
  }

  var glyphKind: MarkGlyphKind {
    switch self {
    case .active, .activeOverriding, .overridden: .success
    case .untrusted, .changed, .dbUnavailable, .absentTrust: .warning
    case .invalid, .unreadable: .errorCircle
    }
  }

  var glyphWidth: CGFloat {
    switch self {
    case .active, .activeOverriding, .overridden: 10
    default: 11
    }
  }

  var glyphColor: Color {
    switch self {
    case .active, .activeOverriding: Color.theme.success
    case .untrusted, .changed: Color.theme.stateWaiting
    case .invalid, .unreadable, .dbUnavailable: Color.theme.danger
    case .overridden, .absentTrust: Color.theme.textMuted
    }
  }

  var badgeForeground: Color { glyphColor }

  var badgeBackground: Color {
    switch self {
    case .active, .activeOverriding: Color.theme.tintSuccess
    case .untrusted, .changed: Color.theme.tintWaiting
    case .invalid, .unreadable, .dbUnavailable: Color.theme.tintRed
    case .overridden, .absentTrust: Color.theme.plainPillFill
    }
  }
}

/// スキル・役割サブパレットで共用する診断・警告行構築、不在信頼抽出、文言整形。
enum HarnessCatalogPresentation {
  static let maxSkippedPreviewNames = 5
  static let maxDescriptionDisplayScalars = 1_024
  static let maxEffectiveDescriptionDisplayScalars = HarnessTextSanitizer.maxToolTitleLimit * 10

  static func safeDisplayName(_ raw: String) -> String {
    let cleaned = HarnessTextSanitizer.sanitizeTitle(raw, limit: 120)
    return cleaned.isEmpty ? "-" : cleaned
  }

  static func layerLabel(_ source: HarnessRoleSource, l10n: LocalizationStore) -> String {
    l10n.string(source == .repository ? .settingsHarnessCatLayerRepo : .settingsHarnessCatLayerUser)
  }

  static func listMeta(
    source: HarnessRoleSource,
    badge: HarnessCatalogEntryBadge,
    overrideStatus: HarnessOverrideStatus,
    isProtectedByTrustableCandidate: Bool = false,
    l10n: LocalizationStore
  ) -> String {
    var parts = [layerLabel(source, l10n: l10n), l10n.string(badge.listStatusKey)]
    switch overrideStatus {
    case .overrideCandidate where badge == .untrusted || badge == .changed:
      parts.append(l10n.string(.settingsHarnessCatNoteCandidate))
    case .protectedFromCandidate where isProtectedByTrustableCandidate:
      parts.append(l10n.string(.settingsHarnessCatNoteProtected))
    case .none, .overrideCandidate, .protectedFromCandidate, .overridesUser,
      .overriddenByRepository:
      break
    }
    return parts.joined(separator: " · ")
  }

  /// 完全読込済みリポジトリ層に存在しない信頼記録を抽出する（同名ユーザー層の有無に関わらず露出）。
  static func absentTrustNames(
    kind: HarnessTrustTargetKind,
    full: HarnessCatalogFullView,
    configSnapshot: HarnessConfigSnapshot
  ) -> [String] {
    guard full.isConfigAvailable, let scope = full.repositoryTarget?.scope else { return [] }
    let present: Set<String>
    switch kind {
    case .skill:
      guard !full.repositorySkillsIncomplete else { return [] }
      present = Set(full.skills.filter { $0.source == .repository }.map(\.name))
        .union(full.skippedRepositorySkills)
    case .role:
      guard !full.repositoryRolesIncomplete else { return [] }
      present = Set(full.roles.filter { $0.source == .repository }.map(\.name))
        .union(full.skippedRepositoryRoles)
    case .instructionFile:
      return []
    }
    return configSnapshot.trustRecords.values
      .filter { $0.scope == scope && $0.kind == kind && !present.contains($0.name) }
      .map(\.name)
      .sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
  }

  static func formatSkippedNames(_ names: [String], l10n: LocalizationStore) -> String {
    let head = names.prefix(maxSkippedPreviewNames).map(safeDisplayName)
    let rest = names.count - head.count
    if rest > 0 {
      return (head + [l10n.format(.settingsHarnessCatMoreItems, rest)]).joined(separator: ", ")
    }
    return head.joined(separator: ", ")
  }

  static func formatLayerDiagnostic(_ diag: HarnessCatalogLayerDiagnostic) -> String {
    let path = HarnessSettingsContext.abbreviateHomePath(diag.path)
    let msg = HarnessTextSanitizer.sanitizeTitle(diag.diagnostic.message, limit: 240)
    return "\(path): \(msg)"
  }

  static func buildCatalogWarningItems(
    layerKind: HarnessCatalogLayerKind,
    full: HarnessCatalogFullView,
    context: HarnessSettingsContext,
    overviewError: String?,
    l10n: LocalizationStore
  ) -> [PaletteModel.RowItem] {
    let isSkills = layerKind == .skills
    var items: [PaletteModel.RowItem] = []

    if let overviewError {
      items.append(PaletteModel.RowItem(label: overviewError, enabled: false, failure: true))
    }
    if !full.isConfigAvailable {
      let key: L10nKey =
        isSkills ? .settingsHarnessSkillDbUnavail : .settingsHarnessRoleDbUnavail
      items.append(PaletteModel.RowItem(label: l10n.string(key), enabled: false, failure: true))
    }
    if context.repositoryTarget == nil {
      items.append(
        PaletteModel.RowItem(
          label: l10n.string(.settingsHarnessCatTargetUnresolved), enabled: false))
    }
    let relevantDiagnostics = full.layerDiagnostics.filter {
      $0.kind == .root || $0.kind == layerKind
    }
    for diag in relevantDiagnostics {
      items.append(
        PaletteModel.RowItem(
          label: formatLayerDiagnostic(diag),
          enabled: false,
          failure: diag.diagnostic.severity == .error))
    }

    let skipped = isSkills ? full.skippedRepositorySkills : full.skippedRepositoryRoles
    if !skipped.isEmpty {
      let namesText = formatSkippedNames(skipped, l10n: l10n)
      let key: L10nKey =
        isSkills
        ? (skipped.count == 1
          ? .settingsHarnessSkillSkippedOne : .settingsHarnessSkillSkippedOther)
        : (skipped.count == 1 ? .settingsHarnessRoleSkippedOne : .settingsHarnessRoleSkippedOther)
      items.append(
        PaletteModel.RowItem(
          label: l10n.format(key, skipped.count, namesText), enabled: false))
    }

    let isIncomplete =
      isSkills
      ? (full.repositorySkillsIncomplete || full.userSkillsIncomplete
        || (full.repositorySkillsContentIncomplete && full.skippedRepositorySkills.isEmpty))
      : (full.repositoryRolesIncomplete || full.userRolesIncomplete
        || (full.repositoryRolesContentIncomplete && full.skippedRepositoryRoles.isEmpty))
    if isIncomplete {
      let key: L10nKey =
        isSkills ? .settingsHarnessSkillIncomplete : .settingsHarnessRoleIncomplete
      items.append(PaletteModel.RowItem(label: l10n.string(key), enabled: false))
    }
    return items
  }

  static func formatAssignment(
    _ assignment: HarnessRoleAssignment?, l10n: LocalizationStore
  ) -> String {
    guard let assignment else {
      return l10n.string(.settingsHarnessRoleInheritParent)
    }
    if let model = assignment.model {
      return "\(assignment.kind.rawValue) / \(safeDisplayName(model))"
    }
    return l10n.format(.settingsHarnessRoleCliDefaultFmt, assignment.kind.rawValue)
  }

  static func formatAssignmentCompact(
    _ assignment: HarnessRoleAssignment?, l10n: LocalizationStore
  ) -> String {
    guard let assignment else {
      return l10n.string(.settingsHarnessRoleInheritParent)
    }
    if let model = assignment.model {
      return "\(assignment.kind.rawValue) / \(safeDisplayName(model))"
    }
    return assignment.kind.rawValue
  }

  static func assignmentSourceLabel(
    _ source: HarnessRoleAssignmentSource, l10n: LocalizationStore
  ) -> String {
    switch source {
    case .workspaceOverride: l10n.string(.settingsHarnessRoleWsOverride)
    case .global: l10n.string(.settingsHarnessRoleGlobalLabel)
    case .inherited: l10n.string(.settingsHarnessRoleInheritParent)
    }
  }

  static func holdReasonLabel(
    _ reason: HarnessReferenceHoldReason, l10n: LocalizationStore
  ) -> String {
    switch reason {
    case .untrustedRepositoryEntry: l10n.string(.settingsHarnessRoleHoldUntrusted)
    case .invalidRepositoryEntry: l10n.string(.settingsHarnessRoleHoldInvRepo)
    case .invalidUserEntry: l10n.string(.settingsHarnessRoleHoldInvUser)
    case .layerUnavailable(.repository): l10n.string(.settingsHarnessRoleHoldRepoLayer)
    case .layerUnavailable(.user): l10n.string(.settingsHarnessRoleHoldUserLayer)
    }
  }
}
