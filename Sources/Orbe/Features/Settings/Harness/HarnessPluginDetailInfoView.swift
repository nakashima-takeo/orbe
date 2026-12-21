import SwiftUI

/// プラグイン詳細の下段の表示データ。同梱要素・診断・衝突は代表（`primary`）だけを対象にし、
/// もう一方の層は 2 層関係の 1 行に層・パスだけを示す。
struct HarnessPluginDetailInfoModel: Equatable {
  let layer: String
  let location: String
  let meta: [HarnessExtensionMetaField]
  let relation: String?
  /// `nil` は定義エラーで配下を読み込んでいない（空のプラグインと区別する）。
  let items: HarnessExtensionPackageItems?
  let diagnostics: HarnessExtensionPreviewSection<HarnessExtensionDiagnosticItem>
  let collisions: HarnessExtensionPreviewSection<HarnessExtensionDiagnosticItem>
  let containsHiddenCharacters: Bool

  init(group: HarnessPluginGroup, view: HarnessExtensionCatalogView, l10n: LocalizationStore) {
    var builder = HarnessExtensionPreviewBuilder()
    let primary = group.primary
    layer = HarnessPluginRows.layerText(group, l10n: l10n)
    location = HarnessSettingsContext.abbreviateHomePath(primary.plugin.resolvedRootPath)
    meta = builder.manifest(primary.plugin.manifest)
    relation = group.secondary.map { secondary in
      let path = HarnessSettingsContext.abbreviateHomePath(secondary.plugin.resolvedRootPath)
      return group.replacesUser
        ? l10n.format(.settingsHarnessPluginInfoReplacedUser, path)
        : l10n.format(.settingsHarnessPluginInfoCandidate, path)
    }
    let conflicted = Set(primary.mcpServers.filter(\.isConflicted).map(\.server.name))
    items = primary.plugin.package.map { builder.package($0, conflictedServers: conflicted) }
    diagnostics = builder.diagnostics(primary.plugin.diagnostics)
    collisions = builder.diagnostics(group.collisions(in: view).map(\.diagnostic))
    containsHiddenCharacters = builder.containsHiddenCharacters
  }
}

/// プラグイン詳細の下段（プラグイン情報・同梱要素・診断と衝突のカード）。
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
      if !model.diagnostics.isEmpty || !model.collisions.isEmpty {
        HarnessExtensionCard(title: l10n.string(.settingsHarnessExtSecDiagnostics)) {
          HarnessExtensionDiagnosticList(section: model.diagnostics)
          HarnessExtensionDiagnosticList(section: model.collisions)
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
