import SwiftUI

enum HarnessPluginRows {
  struct Built<Kind> {
    var kinds: [Kind] = []
    var items: [PaletteModel.RowItem] = []

    mutating func append(_ kind: Kind, _ item: PaletteModel.RowItem) {
      kinds.append(kind)
      items.append(item)
    }
  }

  enum ListRowKind: Equatable {
    case errorBanner
    case untrustedGuide
    case collisions
    case layerDiagnostics
    case plugin(String)
    case empty
  }

  struct ListInput {
    let groups: [HarnessPluginGroup]
    let query: String
    let view: HarnessExtensionCatalogView
    let config: HarnessConfigSnapshot
    let workspaceId: UUID
    let errorMessage: String?
    let l10n: LocalizationStore
  }

  static func buildList(_ input: ListInput) -> Built<ListRowKind> {
    let l10n = input.l10n
    let view = input.view
    var built = Built<ListRowKind>()
    if let message = input.errorMessage
      ?? (input.config.isAvailable ? nil : l10n.string(.settingsHarnessDbUnavailable))
    {
      built.append(
        .errorBanner, PaletteModel.RowItem(label: message, enabled: false, failure: true))
    }
    let query = input.query.trimmingCharacters(in: .whitespaces)
    if query.isEmpty {
      appendListNotices(input, into: &built)
    }
    let matched = input.groups.filter { $0.matches(query) }
    guard !matched.isEmpty else {
      let key: L10nKey =
        input.groups.isEmpty ? .settingsHarnessPluginsEmpty : .settingsHarnessPluginsNoMatch
      built.append(.empty, PaletteModel.RowItem(label: l10n.string(key), enabled: false))
      return built
    }
    for group in matched {
      let enablement = input.config.resolvePluginEnablement(
        for: group.name, workspaceId: input.workspaceId)
      built.append(
        .plugin(group.name),
        pluginRow(group, severity: group.severity(in: view), enablement: enablement, l10n: l10n))
    }
    return built
  }

  private static func appendListNotices(_ input: ListInput, into built: inout Built<ListRowKind>) {
    let l10n = input.l10n
    let view = input.view
    let untrustedCount = view.plugins.filter { $0.plugin.source == .repository }.count
    if input.config.isAvailable, view.repositoryTarget != nil, !view.policy.isRepositoryTrusted,
      untrustedCount > 0
    {
      let label = l10n.format(.settingsHarnessPluginsUntrustedGuide, untrustedCount)
      built.append(
        .untrustedGuide,
        PaletteModel.RowItem(
          label: label, chevron: true,
          customContent: AnyView(
            HarnessPluginRowContent(
              glyph: .warning, glyphColor: Color.theme.stateWaiting, title: label))))
    }
    let collisions = view.mcpCollisions.filter { $0.sources.contains { $0.plugin != nil } }
    if !collisions.isEmpty {
      built.append(
        .collisions,
        PaletteModel.RowItem(
          label: l10n.format(.settingsHarnessPluginsCollisionNote, collisions.count),
          enabled: false))
    }
    let diagnostics = view.layerDiagnostics.filter { $0.section == .root || $0.section == .plugins }
    if !diagnostics.isEmpty {
      built.append(
        .layerDiagnostics,
        PaletteModel.RowItem(
          label: l10n.format(.settingsHarnessPluginsLayerDiagNote, diagnostics.count),
          enabled: false))
    }
  }

  private static func pluginRow(
    _ group: HarnessPluginGroup, severity: HarnessPluginGroup.Severity,
    enablement: HarnessResolvedPluginEnablement, l10n: LocalizationStore
  ) -> PaletteModel.RowItem {
    let glyph: (MarkGlyphKind, Color) =
      if group.isInvalid || severity == .error {
        (.errorCircle, Color.theme.danger)
      } else if !group.isEnabled {
        (.paused, Color.theme.textMuted)
      } else if severity == .warning {
        (.warning, Color.theme.stateWaiting)
      } else {
        (.success, Color.theme.success)
      }
    let title = safeName(group.name)
    let displayName = (group.manifest?.displayName ?? group.manifest?.name).map {
      HarnessTextSanitizer.sanitizeTitle($0, limit: 80)
    }
    let layer = layerText(group, l10n: l10n)
    let meta =
      displayName.flatMap { $0.isEmpty || $0 == group.name ? nil : $0 }
      .map { HarnessExtensionSummary.joined([$0, layer]) } ?? layer
    let status = statusText(group, enablement: enablement, l10n: l10n)
    return PaletteModel.RowItem(
      label: title + "  " + status, chevron: true, inherited: !group.isEnabled,
      customContent: AnyView(
        HarnessPluginRowContent(
          glyph: glyph.0, glyphColor: glyph.1, title: title, meta: meta,
          replacesUser: group.replacesUser, trailingMeta: status, muted: !group.isEnabled)))
  }

  static func layerText(_ group: HarnessPluginGroup, l10n: LocalizationStore) -> String {
    if group.replacesUser { return l10n.string(.settingsHarnessPluginsLayerRepoReplacing) }
    switch group.primary.plugin.source {
    case .repository:
      return l10n.string(.settingsHarnessPluginsLayerRepo)
    case .user:
      return l10n.string(
        group.hasUntrustedRepository
          ? .settingsHarnessPluginsLayerUserCandidate : .settingsHarnessPluginsLayerUser)
    }
  }

  static func statusText(
    _ group: HarnessPluginGroup, enablement: HarnessResolvedPluginEnablement,
    l10n: LocalizationStore
  ) -> String {
    if group.isInvalid { return l10n.string(.settingsHarnessExtInvalidBadge) }
    if group.isUntrustedRepositoryOnly { return l10n.string(.settingsHarnessExtUntrusted) }
    guard group.isEnabled else {
      return l10n.string(
        enablement.workspaceOverride == false
          ? .settingsHarnessPluginsStatusDisabledWs : .settingsHarnessPluginsStatusDisabled)
    }
    var parts = [l10n.string(.settingsHarnessPluginsStatusEnabled)]
    if let package = group.package {
      let counts: [(L10nKey, Int)] = [
        (.settingsHarnessExtCountSkills, package.skillGroups.count),
        (.settingsHarnessExtCountAgents, package.agentGroups.count),
        (.settingsHarnessExtCountMcp, package.mcpServers.count),
        (.settingsHarnessExtCountHooks, package.hooks.count),
      ]
      parts += counts.filter { $0.1 > 0 }.map { l10n.format($0.0, $0.1) }
    }
    return HarnessExtensionSummary.joined(parts)
  }

  static func safeName(_ name: String) -> String {
    let sanitized = HarnessTextSanitizer.sanitizeApprovalIdentifier(name, limit: 80)
    return sanitized.isEmpty ? "-" : sanitized
  }
}

struct HarnessPluginRowContent: View {
  let glyph: MarkGlyphKind
  let glyphColor: Color
  let title: String
  var meta: String?
  var replacesUser = false
  var trailingMeta: String?
  var muted = false

  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      MarkGlyph(kind: glyph, width: 11, color: glyphColor)
        .frame(width: 14)
      if let trailingMeta, !trailingMeta.isEmpty {
        let status = fontResolver.text(trailingMeta, base: Theme.Typography.meta)
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
        ViewThatFits(in: .horizontal) {
          HStack(spacing: Theme.Space.step) {
            nameAndLayer
            Spacer(minLength: Theme.Space.tick)
            status.lineLimit(1)
          }
          VStack(alignment: .leading, spacing: Theme.Space.hair) {
            nameAndLayer
            status.fixedSize(horizontal: false, vertical: true)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
      } else {
        nameAndLayer
        Spacer(minLength: Theme.Space.tick)
      }
      Text("›")
        .font(Font.theme.workspaceName)
        .foregroundStyle(Color.theme.textMuted)
    }
  }

  private var nameAndLayer: some View {
    HStack(spacing: Theme.Space.step) {
      fontResolver.text(title, base: Theme.Typography.workspaceName)
        .font(Font.theme.workspaceName)
        .foregroundStyle(muted ? Color.theme.textMuted : Color.theme.textPrimary)
        .lineLimit(1)
        .layoutPriority(1)
      if replacesUser {
        MarkGlyph(kind: .arrowUp, width: 8, color: Color.theme.accentBright)
      }
      if let meta, !meta.isEmpty {
        fontResolver.text(meta, base: Theme.Typography.meta)
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
          .truncationMode(.tail)
      }
    }
  }
}
