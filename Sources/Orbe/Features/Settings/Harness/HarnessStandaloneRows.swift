import SwiftUI

enum HarnessStandaloneRows {
  enum RowKind: Equatable {
    case errorBanner
    case untrustedGuide
  }

  struct Input {
    let view: HarnessExtensionCatalogView
    let config: HarnessConfigSnapshot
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
    return built
  }

  private static func untrustedGuideLabel(
    _ view: HarnessExtensionCatalogView, l10n: LocalizationStore
  ) -> String? {
    guard view.repositoryTarget != nil, !view.policy.isRepositoryTrusted,
      let repository = view.repositoryStandalone
    else { return nil }
    let count =
      repository.skillGroups.count + repository.agentGroups.count + repository.mcpServers.count
      + repository.hooks.count
    if count > 0 {
      return l10n.format(.settingsHarnessStandaloneUntrustedGuide, count)
    }
    guard !repository.diagnostics.isEmpty || HarnessStandaloneModel.isIncomplete(repository)
    else { return nil }
    return l10n.string(.settingsHarnessStandaloneUntrustedReview)
  }
}
