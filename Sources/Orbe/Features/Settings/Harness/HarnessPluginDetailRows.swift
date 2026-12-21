import SwiftUI

/// プラグイン詳細の上段（未信頼の誘導・有効設定・役割のモデル優先順）。
extension HarnessPluginRows {
  enum DetailRowKind: Equatable {
    case errorBanner
    case untrustedGuide
    case enablementHeader
    case globalEnablement
    case workspaceEnablement
    case rolesHeader
    case rolesHidden
    case role(String)
  }

  struct DetailInput {
    let group: HarnessPluginGroup
    let config: HarnessConfigSnapshot
    let workspaceId: UUID
    let workspaceName: String
    let hasTarget: Bool
    let errorMessage: String?
    let l10n: LocalizationStore
  }

  static func buildDetail(_ input: DetailInput) -> Built<DetailRowKind> {
    let l10n = input.l10n
    let group = input.group
    let available = input.config.isAvailable
    var built = Built<DetailRowKind>()
    if let message = input.errorMessage
      ?? (available ? nil : l10n.string(.settingsHarnessDbUnavailable))
    {
      built.append(
        .errorBanner, PaletteModel.RowItem(label: message, enabled: false, failure: true))
    }
    if group.hasUntrustedRepository {
      let label = l10n.string(
        group.isUntrustedRepositoryOnly
          ? .settingsHarnessPluginDetailUntrustedRepo
          : .settingsHarnessPluginDetailCandidate)
      built.append(
        .untrustedGuide,
        PaletteModel.RowItem(
          label: label, chevron: true, enabled: available && input.hasTarget,
          customContent: AnyView(
            HarnessPluginRowContent(
              glyph: .warning, glyphColor: Color.theme.stateWaiting, title: label))))
    }
    if HarnessIdentifier.isValidPluginName(group.name) {
      appendEnablement(input, into: &built)
    }
    appendRoles(input, into: &built)
    return built
  }

  private static func appendEnablement(_ input: DetailInput, into built: inout Built<DetailRowKind>)
  {
    let l10n = input.l10n
    let available = input.config.isAvailable
    let enablement = input.config.resolvePluginEnablement(
      for: input.group.name, workspaceId: input.workspaceId)
    built.append(
      .enablementHeader, sectionHeader(l10n.string(.settingsHarnessPluginDetailSecEnablement)))

    let globalTitle = l10n.string(.settingsScopeGlobal)
    let globalValue = enabledText(enablement.isGloballyEnabled, l10n: l10n)
    let globalNote = enablement.workspaceOverride.map {
      l10n.format(.settingsHarnessPluginDetailWsEffective, enabledText($0, l10n: l10n))
    }
    built.append(
      .globalEnablement,
      PaletteModel.RowItem(
        label: globalTitle + "  " + globalValue, enabled: available,
        customContent: AnyView(
          HarnessSettingsRowContent(
            title: globalTitle, meta: globalNote, trailingMeta: globalValue,
            showsChevron: false))))

    let inherited = enablement.workspaceOverride == nil
    let workspaceTitle = l10n.format(
      .settingsHarnessPluginDetailWorkspace,
      HarnessTextSanitizer.sanitizeTitle(input.workspaceName, limit: 40))
    let workspaceValue = enabledText(enablement.isEnabled, l10n: l10n)
    built.append(
      .workspaceEnablement,
      PaletteModel.RowItem(
        label: workspaceTitle + "  " + workspaceValue, enabled: available, inherited: inherited,
        customContent: AnyView(
          HarnessSettingsRowContent(
            title: workspaceTitle, meta: inherited ? l10n.string(.settingsInheritedNote) : nil,
            trailingMeta: workspaceValue, inherited: inherited, showsChevron: false))))
  }

  private static func appendRoles(_ input: DetailInput, into built: inout Built<DetailRowKind>) {
    let l10n = input.l10n
    let group = input.group
    let roles = group.editableRoles
    if !roles.isEmpty {
      built.append(.rolesHeader, sectionHeader(l10n.string(.settingsHarnessPluginDetailSecRoles)))
      for role in roles {
        built.append(.role(role.name.rawValue), roleRow(role, input: input))
      }
    } else if !group.isEnabled, group.package?.roles.isEmpty == false {
      built.append(.rolesHeader, sectionHeader(l10n.string(.settingsHarnessPluginDetailSecRoles)))
      built.append(
        .rolesHidden,
        PaletteModel.RowItem(
          label: l10n.string(.settingsHarnessPluginDetailRolesHidden), enabled: false))
    }
  }

  private static func roleRow(
    _ role: HarnessExtensionRole, input: DetailInput
  ) -> PaletteModel.RowItem {
    let l10n = input.l10n
    let name = role.name.rawValue
    let description = role.description.map { HarnessTextSanitizer.sanitizeTitle($0, limit: 120) }
    let instructions =
      role.instructions == nil ? nil : l10n.string(.settingsHarnessPluginDetailInstructions)
    let meta = [description, instructions].compactMap { $0 }.filter { !$0.isEmpty }
    let priority = input.config.resolveRoleFallbackPriority(
      for: name, workspaceId: input.workspaceId)
    let summary =
      priority.isRoleSpecific
      ? HarnessFallbackPriorityRows.summary(priority.effectiveChain, l10n: l10n)
      : l10n.string(.settingsHarnessRoleInheritChain)
    return PaletteModel.RowItem(
      label: name + "  " + summary, chevron: true, enabled: input.config.isAvailable,
      customContent: AnyView(
        HarnessSettingsRowContent(
          title: name, meta: meta.isEmpty ? nil : HarnessExtensionSummary.joined(meta),
          trailingMeta: summary)))
  }

  private static func enabledText(_ enabled: Bool, l10n: LocalizationStore) -> String {
    l10n.string(
      enabled ? .settingsHarnessPluginsStatusEnabled : .settingsHarnessPluginsStatusDisabled)
  }

  private static func sectionHeader(_ title: String) -> PaletteModel.RowItem {
    PaletteModel.RowItem(label: title, chevron: false, enabled: false, sectionHeader: true)
  }
}
