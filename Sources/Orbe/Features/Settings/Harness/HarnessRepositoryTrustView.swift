import SwiftUI

struct HarnessRepositoryTrustView: View {
  let model: HarnessRepositoryTrustModel
  let onTrust: () -> Void
  let onRevoke: () -> Void
  let onCopyRaw: (String) -> Void
  @Environment(\.localization) private var l10n

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Space.beat) {
      if let errorMessage = model.errorMessage {
        HarnessSettingsBanner(style: .danger, message: errorMessage)
      }
      if model.state == .databaseUnavailable {
        HarnessSettingsBanner(style: .danger, message: l10n.string(.settingsHarnessDbUnavailable))
      }
      header
      permissionNotice
      previewWarnings
      if model.canTrust || model.canRevoke {
        actionRow
      }
      if model.state != .unresolved {
        HarnessRepositoryTrustPreview(model: model, onCopyRaw: onCopyRaw)
      }
    }
    .padding(.horizontal, Theme.Space.bar)
    .padding(.top, Theme.Space.beat)
    .padding(.bottom, Theme.Space.bar)
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: Theme.Space.tick) {
      HStack(spacing: Theme.Space.step) {
        Text(model.targetName ?? l10n.string(.settingsHarnessExtTargetUnresolved))
          .font(Font.theme.labelStrong)
          .foregroundStyle(Color.theme.textPrimary)
          .lineLimit(1)
          .truncationMode(.middle)
        if model.state != .unresolved {
          HarnessExtensionPill(
            text: l10n.string(
              model.isGitScope
                ? .settingsHarnessRepoTrustScopeGit : .settingsHarnessRepoTrustScopeFolder),
            tone: .plain)
        }
        HarnessExtensionPill(text: l10n.string(stateBadge.key), tone: stateBadge.tone)
        Spacer(minLength: 0)
      }
      if let targetPath = model.targetPath {
        Text(targetPath)
          .font(Font.theme.codeSmall)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
          .truncationMode(.middle)
          .textSelection(.enabled)
      }
      if case .trusted(let date?) = model.state {
        Text(l10n.format(.settingsHarnessRepoTrustTrustedAt, Self.dateText(date, l10n: l10n)))
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
      }
    }
  }

  private var stateBadge: (key: L10nKey, tone: HarnessExtensionPill.Tone) {
    switch model.state {
    case .unresolved: (.settingsHarnessExtTargetUnresolved, .plain)
    case .databaseUnavailable: (.settingsHarnessExtDbUnavailable, .danger)
    case .trustedAsWorkspace, .trusted: (.settingsHarnessExtTrusted, .success)
    case .untrusted: (.settingsHarnessExtUntrusted, .waiting)
    }
  }

  @ViewBuilder private var permissionNotice: some View {
    switch model.state {
    case .unresolved:
      Text(l10n.string(.settingsHarnessRepoTrustUnresolvedBody))
        .font(Font.theme.bodySmall)
        .foregroundStyle(Color.theme.textMuted)
        .fixedSize(horizontal: false, vertical: true)
    case .untrusted:
      HarnessSettingsBanner(
        style: .warning,
        message: l10n.string(
          model.isGitScope ? .settingsHarnessRepoTrustWarnRepo : .settingsHarnessRepoTrustWarnFolder
        ))
    case .trustedAsWorkspace:
      trustedNote(.settingsHarnessRepoTrustWorkspaceNote)
    case .trusted:
      trustedNote(.settingsHarnessRepoTrustTrustedNote)
    case .databaseUnavailable:
      EmptyView()
    }
  }

  private func trustedNote(_ key: L10nKey) -> some View {
    Text(l10n.string(key))
      .font(Font.theme.meta)
      .foregroundStyle(Color.theme.textMuted)
      .lineSpacing(2)
      .fixedSize(horizontal: false, vertical: true)
  }

  @ViewBuilder private var previewWarnings: some View {
    if model.state != .unresolved {
      if model.containsHiddenCharacters {
        HarnessSettingsBanner(style: .warning, message: l10n.string(.settingsHarnessExtHiddenWarn))
      }
      if model.hasTruncatedContent {
        HarnessSettingsBanner(
          style: .warning, message: l10n.string(.settingsHarnessRepoTrustTruncatedWarn))
      }
      if model.isIncomplete {
        HarnessSettingsBanner(
          style: .warning, message: l10n.string(.settingsHarnessRepoTrustIncompleteWarn))
      }
    }
  }

  private var actionRow: some View {
    HStack(spacing: Theme.Space.step) {
      if model.canTrust {
        Button(
          l10n.string(
            model.isGitScope
              ? .settingsHarnessRepoTrustActionRepo : .settingsHarnessRepoTrustActionFolder),
          action: onTrust
        )
        .buttonStyle(DSPrimaryButtonStyle())
      }
      if model.canRevoke {
        Button(l10n.string(.settingsHarnessRepoTrustActionRevoke), action: onRevoke)
          .buttonStyle(DSSecondaryButtonStyle())
      }
      Spacer(minLength: 0)
    }
  }

  static func dateText(_ date: Date, l10n: LocalizationStore) -> String {
    let formatter = DateFormatter()
    formatter.locale = l10n.language.dateLocale
    formatter.dateStyle = .medium
    formatter.timeStyle = .short
    return formatter.string(from: date)
  }
}

struct HarnessRepositoryTrustPreview: View {
  let model: HarnessRepositoryTrustModel
  let onCopyRaw: (String) -> Void
  @Environment(\.localization) private var l10n

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Space.beat) {
      HarnessExtensionCard(title: l10n.string(.settingsHarnessRepoTrustSummaryTitle)) {
        Text(model.isEmpty ? l10n.string(.settingsHarnessRepoTrustEmpty) : countsText)
          .font(Font.theme.bodySmall)
          .foregroundStyle(Color.theme.textSecondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      if !model.plugins.isEmpty {
        sectionTitle(.settingsHarnessRepoTrustSecPlugins)
        ForEach(Array(model.plugins.items.enumerated()), id: \.offset) { _, card in
          pluginCard(card)
        }
        HarnessExtensionOmittedNote(count: model.plugins.omitted)
      }
      if !model.standalone.isEmpty || !model.standalone.diagnostics.isEmpty
        || model.standalone.incomplete
      {
        sectionTitle(.settingsHarnessRepoTrustSecStandalone)
        HarnessExtensionCard {
          HarnessExtensionPackageItemsView(items: model.standalone, onCopyRaw: onCopyRaw)
        }
      }
      if !model.layerDiagnostics.isEmpty {
        sectionTitle(.settingsHarnessRepoTrustSecDiagnostics)
        HarnessExtensionCard {
          HarnessExtensionDiagnosticList(section: model.layerDiagnostics)
        }
      }
    }
  }

  private var countsText: String {
    let standalone = model.standalone
    let diagnostics =
      model.layerDiagnostics.count + standalone.diagnostics.count
      + model.plugins.items.reduce(0) { $0 + $1.diagnostics.count }
    let parts: [(L10nKey, Int)] = [
      (.settingsHarnessExtCountPlugins, model.plugins.count),
      (.settingsHarnessExtCountMcp, standalone.mcpServers.count),
      (.settingsHarnessExtCountHooks, standalone.hooks.count),
      (.settingsHarnessExtCountAgents, standalone.agents.displayCount ?? standalone.agents.count),
      (.settingsHarnessExtCountSkills, standalone.skills.displayCount ?? standalone.skills.count),
      (.settingsHarnessExtCountDiagnostics, diagnostics),
    ]
    return HarnessExtensionSummary.joined(
      parts.filter { $0.1 > 0 }.map { l10n.format($0.0, $0.1) })
  }

  private func sectionTitle(_ key: L10nKey) -> some View {
    Text(l10n.string(key))
      .font(Font.theme.meta)
      .foregroundStyle(Color.theme.textMuted)
      .padding(.top, Theme.Space.tick)
  }

  private func pluginCard(_ card: HarnessRepositoryTrustModel.PluginCard) -> some View {
    HarnessExtensionCard {
      HarnessExtensionItemHeader(name: card.name.text, isInvalid: card.isInvalid)
      if card.replacesUser {
        HarnessExtensionPill(text: l10n.string(.settingsHarnessExtReplacesUser), tone: .waiting)
      }
      HarnessExtensionMetaFieldsView(fields: card.meta)
      HarnessExtensionDiagnosticList(section: card.diagnostics)
      if let items = card.items {
        HarnessExtensionPackageItemsView(items: items, onCopyRaw: onCopyRaw)
      } else {
        Text(l10n.string(.settingsHarnessExtPackageUnreadable))
          .font(Font.theme.bodySmall)
          .foregroundStyle(Color.theme.danger)
          .fixedSize(horizontal: false, vertical: true)
      }
      if !card.notes.isEmpty {
        VStack(alignment: .leading, spacing: Theme.Space.step) {
          Text(l10n.string(.settingsHarnessExtSecUnsupported))
            .font(Font.theme.meta)
            .foregroundStyle(Color.theme.textMuted)
          HarnessExtensionDiagnosticList(section: card.notes)
        }
      }
    }
  }
}
