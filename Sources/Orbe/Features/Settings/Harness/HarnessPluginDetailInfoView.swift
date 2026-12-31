import SwiftUI

struct HarnessPluginDetailInfoModel: Equatable {
  let layer: String
  let location: String
  let source: String?
  let meta: [HarnessExtensionMetaField]
  let relation: String?
  let items: HarnessExtensionPackageItems?
  let notes: HarnessExtensionPreviewSection<HarnessExtensionDiagnosticItem>
  let diagnostics: HarnessExtensionPreviewSection<HarnessExtensionDiagnosticItem>
  let containsHiddenCharacters: Bool

  init(
    group: HarnessPluginGroup, registered: HarnessRegisteredPlugin?, l10n: LocalizationStore
  ) {
    var builder = HarnessExtensionPreviewBuilder()
    let primary = group.primary
    layer = HarnessPluginRows.layerText(group, l10n: l10n)
    location = HarnessSettingsContext.abbreviateHomePath(primary.plugin.resolvedRootPath)
    let registration = registered.map(HarnessPluginRows.sourceText)
    source = group.replacesUser ? nil : registration
    meta = builder.manifest(primary.plugin.manifest)
    relation = group.secondary.map { secondary in
      let path = HarnessSettingsContext.abbreviateHomePath(secondary.plugin.resolvedRootPath)
      return group.replacesUser
        ? l10n.format(.settingsHarnessPluginInfoReplacedUser, registration ?? path)
        : l10n.format(.settingsHarnessPluginInfoCandidate, path)
    }
    items = primary.plugin.package.map { builder.package($0, mcpServers: primary.mcpServers) }
    notes = builder.diagnostics(primary.plugin.diagnostics.filter { !$0.needsReview })
    diagnostics = builder.diagnostics(primary.plugin.diagnostics.filter(\.needsReview))
    containsHiddenCharacters = builder.containsHiddenCharacters
  }
}

struct HarnessPluginDetailInfoView: View {
  let model: HarnessPluginDetailInfoModel
  let onCopyRaw: (String) -> Void
  @Environment(\.localization) private var l10n

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Space.beat) {
      HarnessExtensionCard(title: l10n.string(.settingsHarnessPluginInfoTitle)) {
        HarnessExtensionLabeledValue(
          label: l10n.string(.settingsHarnessPluginInfoLayer), value: model.layer)
        HarnessExtensionLabeledValue(
          label: l10n.string(.settingsHarnessPluginInfoLocation), value: model.location)
        if let source = model.source {
          HarnessExtensionLabeledValue(
            label: l10n.string(.settingsHarnessPluginDetailSecSource), value: source)
        }
        HarnessExtensionMetaFieldsView(fields: model.meta)
        if let relation = model.relation {
          Text(relation)
            .font(Font.theme.meta)
            .foregroundStyle(Color.theme.textMuted)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      HarnessExtensionCard(title: l10n.string(.settingsHarnessPluginInfoBundledTitle)) {
        if model.containsHiddenCharacters {
          HarnessSettingsBanner(
            style: .warning, message: l10n.string(.settingsHarnessExtHiddenWarn))
        }
        bundledItems
      }
      if !model.notes.isEmpty {
        HarnessExtensionCard(title: l10n.string(.settingsHarnessExtSecUnsupported)) {
          HarnessExtensionDiagnosticList(section: model.notes)
        }
      }
      if !model.diagnostics.isEmpty {
        HarnessExtensionCard(title: l10n.string(.settingsHarnessExtSecDiagnostics)) {
          HarnessExtensionDiagnosticList(section: model.diagnostics)
        }
      }
    }
    .padding(.horizontal, Theme.Space.bar)
    .padding(.top, Theme.Space.tick)
    .padding(.bottom, Theme.Space.bar)
  }

  @ViewBuilder private var bundledItems: some View {
    if let items = model.items {
      if items.isEmpty && items.diagnostics.isEmpty && !items.incomplete {
        note(l10n.string(.settingsHarnessExtPackageEmpty), color: Color.theme.textMuted)
      } else {
        HarnessExtensionPackageItemsView(items: items, onCopyRaw: onCopyRaw)
      }
    } else {
      note(l10n.string(.settingsHarnessExtPackageUnreadable), color: Color.theme.danger)
    }
  }

  private func note(_ text: String, color: Color) -> some View {
    Text(text)
      .font(Font.theme.bodySmall)
      .foregroundStyle(color)
      .fixedSize(horizontal: false, vertical: true)
  }
}
