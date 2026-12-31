import SwiftUI

extension HarnessPluginRows {
  enum DetailRowKind: Equatable {
    case errorBanner
    case untrustedGuide
    case enablementHeader
    case globalEnablement
    case workspaceEnablement
    case sourceHeader
    case autoUpdate
    case autoUpdateFailure
    case update
    case unregister
  }

  struct DetailInput {
    let group: HarnessPluginGroup
    let config: HarnessConfigSnapshot
    let workspaceId: UUID
    let workspaceName: String
    let hasTarget: Bool
    let registered: HarnessRegisteredPlugin?
    let canChangeRegistration: Bool
    let lastCheck: HarnessPluginCoordinator.Check?
    let updateProgress: HarnessPluginProgress?
    let updateResult: HarnessPluginUpdateResult?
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
    if let registered = input.registered {
      appendRegistration(registered, input, into: &built)
    }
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
            title: globalTitle, meta: globalNote, trailingMeta: globalValue))))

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
            trailingMeta: workspaceValue, inherited: inherited))))
  }

  static func enabledText(_ enabled: Bool, l10n: LocalizationStore) -> String {
    l10n.string(
      enabled ? .settingsHarnessPluginsStatusEnabled : .settingsHarnessPluginsStatusDisabled)
  }

  static func sectionHeader(_ title: String) -> PaletteModel.RowItem {
    PaletteModel.RowItem(label: title, chevron: false, enabled: false, sectionHeader: true)
  }
}
