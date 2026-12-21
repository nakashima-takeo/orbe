import SwiftUI

/// 「ローカル単発」下段（配置と構成・単発の定義・診断のカード）。
struct HarnessStandaloneDetailView: View {
  let model: HarnessStandaloneModel
  let onCopyRaw: (String) -> Void
  @Environment(\.localization) private var l10n

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Space.beat) {
      HarnessExtensionCard(title: l10n.string(.settingsHarnessStandaloneLayoutTitle)) {
        HarnessExtensionLabeledValue(
          label: l10n.string(.settingsHarnessStandaloneUserLayer), value: model.userPath)
        repositoryLayerRow
        if let counts = countsText {
          Text(counts)
            .font(Font.theme.bodySmall)
            .foregroundStyle(Color.theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      HarnessExtensionCard(title: l10n.string(.settingsHarnessStandaloneDefsTitle)) {
        definitionWarnings
        if !model.items.isEmpty {
          HarnessExtensionPackageItemsView(items: model.items, onCopyRaw: onCopyRaw)
        } else if !model.isIncomplete {
          Text(l10n.string(.settingsHarnessStandaloneEmpty))
            .font(Font.theme.bodySmall)
            .foregroundStyle(Color.theme.textMuted)
            .fixedSize(horizontal: false, vertical: true)
        }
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

  private var repositoryLayerRow: some View {
    HStack(alignment: .firstTextBaseline, spacing: Theme.Space.step) {
      Text(l10n.string(.settingsHarnessStandaloneRepoLayer))
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)
        .frame(width: 96, alignment: .leading)
      Text(model.repositoryPath ?? l10n.string(.settingsHarnessExtTargetUnresolved))
        .font(Font.theme.bodySmall)
        .foregroundStyle(Color.theme.textPrimary)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
      if let pill = statePill {
        HarnessExtensionPill(text: l10n.string(pill.key), tone: pill.tone)
      }
    }
  }

  private var statePill: (key: L10nKey, tone: HarnessExtensionPill.Tone)? {
    switch model.repositoryState {
    case .unresolved: nil
    case .databaseUnavailable: (.settingsHarnessExtDbUnavailable, .danger)
    case .trusted: (.settingsHarnessExtTrusted, .success)
    case .untrusted: (.settingsHarnessExtUntrusted, .waiting)
    }
  }

  /// 論理件数（同名の 2 層定義は 1 件）。定義が無ければ出さない（空であることは定義カードが示す）。
  private var countsText: String? {
    let counts = model.counts
    let parts: [(L10nKey, Int)] = [
      (.settingsHarnessExtCountMcp, counts.mcpServers),
      (.settingsHarnessExtCountHooks, counts.hooks),
      (.settingsHarnessExtCountRoles, counts.roles),
      (.settingsHarnessExtCountSkills, counts.skills),
    ]
    let texts = parts.filter { $0.1 > 0 }.map { l10n.format($0.0, $0.1) }
    return texts.isEmpty ? nil : HarnessExtensionSummary.joined(texts)
  }

  @ViewBuilder private var definitionWarnings: some View {
    if model.containsHiddenCharacters {
      HarnessSettingsBanner(style: .warning, message: l10n.string(.settingsHarnessExtHiddenWarn))
    }
    if model.hasTruncatedContent {
      HarnessSettingsBanner(
        style: .warning, message: l10n.string(.settingsHarnessStandaloneTruncatedWarn))
    }
    if model.isIncomplete {
      HarnessSettingsBanner(
        style: .warning, message: l10n.string(.settingsHarnessStandaloneIncomplete))
    }
  }
}
