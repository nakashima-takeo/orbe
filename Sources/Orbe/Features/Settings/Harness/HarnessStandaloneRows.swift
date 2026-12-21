import SwiftUI

/// 「ローカル単発」上段の行（エラー・未信頼リポジトリの誘導・単発役割のモデル優先順）。
enum HarnessStandaloneRows {
  enum RowKind: Equatable {
    case errorBanner
    case untrustedGuide
    case rolesHeader
    case noRoles
    case role(String)
  }

  struct Input {
    let view: HarnessExtensionCatalogView
    let config: HarnessConfigSnapshot
    let workspaceId: UUID
    let errorMessage: String?
    let l10n: LocalizationStore
  }

  static func build(_ input: Input) -> HarnessPluginRows.Built<RowKind> {
    let l10n = input.l10n
    var built = HarnessPluginRows.Built<RowKind>()
    if let message = input.errorMessage
      ?? (input.config.isAvailable ? nil : l10n.string(.settingsHarnessDbUnavailable))
    {
      built.append(
        .errorBanner, PaletteModel.RowItem(label: message, enabled: false, failure: true))
    }
    if input.config.isAvailable, let label = untrustedGuideLabel(input.view, l10n: l10n) {
      built.append(
        .untrustedGuide,
        PaletteModel.RowItem(
          label: label, chevron: true,
          customContent: AnyView(
            HarnessPluginRowContent(
              glyph: .warning, glyphColor: Color.theme.stateWaiting, title: label))))
    }
    appendRoles(input, into: &built)
    return built
  }

  /// 優先順を編集できる単発役割（実行対象で定義が正常なもの）。名前の生 UTF-8 昇順。
  static func editableRoles(in view: HarnessExtensionCatalogView) -> [HarnessExtensionRoleEntry] {
    allRoles(in: view)
      .filter { $0.isActive && $0.role.validity == .valid }
      .sorted { $0.role.name.rawValue.utf8.lexicographicallyPrecedes($1.role.name.rawValue.utf8) }
  }

  private static func allRoles(in view: HarnessExtensionCatalogView) -> [HarnessExtensionRoleEntry]
  {
    view.userStandalone.roles + (view.repositoryStandalone?.roles ?? [])
  }

  /// 未信頼の `.orbe/` に単発の定義・診断があるか、読み込みが不完全なときの誘導文。
  private static func untrustedGuideLabel(
    _ view: HarnessExtensionCatalogView, l10n: LocalizationStore
  ) -> String? {
    guard view.repositoryTarget != nil, !view.policy.isRepositoryTrusted,
      let repository = view.repositoryStandalone
    else { return nil }
    let count =
      repository.skills.count + repository.roles.count + repository.mcpServers.count
      + repository.hooks.count
    if count > 0 {
      return l10n.format(.settingsHarnessStandaloneUntrustedGuide, count)
    }
    guard !repository.diagnostics.isEmpty || HarnessStandaloneModel.isIncomplete(repository)
    else { return nil }
    return l10n.string(.settingsHarnessStandaloneUntrustedReview)
  }

  private static func appendRoles(
    _ input: Input, into built: inout HarnessPluginRows.Built<RowKind>
  ) {
    let l10n = input.l10n
    guard !allRoles(in: input.view).isEmpty else { return }
    built.append(
      .rolesHeader,
      PaletteModel.RowItem(
        label: l10n.string(.settingsHarnessStandaloneSecRoles), chevron: false, enabled: false,
        sectionHeader: true))
    let roles = editableRoles(in: input.view)
    guard !roles.isEmpty else {
      built.append(
        .noRoles,
        PaletteModel.RowItem(
          label: l10n.string(.settingsHarnessStandaloneNoRoles), enabled: false))
      return
    }
    for entry in roles {
      built.append(.role(entry.role.name.rawValue), roleRow(entry, input: input))
    }
  }

  private static func roleRow(
    _ entry: HarnessExtensionRoleEntry, input: Input
  ) -> PaletteModel.RowItem {
    let l10n = input.l10n
    let role = entry.role
    let name = role.name.rawValue
    let description = role.description.map { HarnessTextSanitizer.sanitizeTitle($0, limit: 120) }
    let instructions =
      role.instructions == nil ? nil : l10n.string(.settingsHarnessStandaloneInstructions)
    let meta = [layerText(entry, l10n: l10n), description, instructions].compactMap { $0 }
      .filter { !$0.isEmpty }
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
          title: name, meta: HarnessExtensionSummary.joined(meta), trailingMeta: summary,
          overridesUser: entry.overrideStatus == .overridesUser)))
  }

  private static func layerText(
    _ entry: HarnessExtensionRoleEntry, l10n: LocalizationStore
  ) -> String {
    switch (entry.role.source, entry.overrideStatus) {
    case (.repository, .overridesUser): l10n.string(.settingsHarnessStandaloneRepoOverriding)
    case (.repository, _): l10n.string(.settingsHarnessStandaloneRepo)
    case (.user, .protectedFromCandidate): l10n.string(.settingsHarnessStandaloneUserCandidate)
    case (.user, _): l10n.string(.settingsHarnessStandaloneUser)
    }
  }
}
