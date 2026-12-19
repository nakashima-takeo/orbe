import SwiftUI

/// 役割一覧 1 段目（`定義・信頼` / `割り当て` の 2 タブ）の行種別・セグメント・行生成補助。
enum HarnessRoleRows {
  enum CatalogRowKind: Equatable {
    case banner
    case sectionHeader
    case role(HarnessRoleIdentity)
    case absentTrust(String)
    case empty
  }

  enum AssignmentListRowKind: Equatable {
    case banner
    case sectionHeader
    case roleName(String)
    case empty
  }

  struct CatalogBuildResult {
    let kinds: [CatalogRowKind]
    let items: [PaletteModel.RowItem]
  }

  struct AssignmentListBuildResult {
    var kinds: [AssignmentListRowKind] = []
    var items: [PaletteModel.RowItem] = []
  }

  private struct AssignmentRowContext {
    let full: HarnessCatalogFullView
    let configSnapshot: HarnessConfigSnapshot
    let workspaceId: UUID
    let l10n: LocalizationStore
  }

  static func buildListSegments(
    full: HarnessCatalogFullView,
    configSnapshot: HarnessConfigSnapshot,
    workspaceId: UUID,
    activeTab: HarnessRolesSubpaletteController.ListTab,
    l10n: LocalizationStore
  ) -> [PaletteModel.Segment] {
    let hasCatalogIssue = full.untrustedRoleCount > 0 || full.invalidRoleCount > 0
    let hasAnyAssignment =
      configSnapshot.isAvailable
      && (!configSnapshot.fallback.globalRoleChains.isEmpty
        || !(configSnapshot.fallback.workspaceRoleChains[workspaceId] ?? [:]).isEmpty)
    return [
      PaletteModel.Segment(
        label: l10n.string(.settingsHarnessRoleTabCatalog),
        indicator: hasCatalogIssue ? .dirty : .none,
        active: activeTab == .catalog),
      PaletteModel.Segment(
        label: l10n.string(.settingsHarnessRoleTabAssign),
        indicator: hasAnyAssignment ? .saved : .none,
        active: activeTab == .assignments),
    ]
  }

  static func buildCatalogList(
    full: HarnessCatalogFullView,
    configSnapshot: HarnessConfigSnapshot,
    context: HarnessSettingsContext,
    overviewError: String?,
    l10n: LocalizationStore
  ) -> CatalogBuildResult {
    var kinds: [CatalogRowKind] = []
    var items: [PaletteModel.RowItem] = []

    let warningItems = HarnessCatalogPresentation.buildCatalogWarningItems(
      layerKind: .roles, full: full, context: context, overviewError: overviewError, l10n: l10n)
    for item in warningItems {
      kinds.append(.banner)
      items.append(item)
    }

    let protectedCandidateNames: Set<String> =
      full.isConfigAvailable
      ? Set(full.roles.filter { $0.source == .repository && $0.canTrust }.map(\.name))
        .union(full.skippedRepositoryRoles)
      : []

    for entry in full.roles {
      kinds.append(.role(entry.identity))
      items.append(
        makeCatalogRoleRow(
          entry: entry, isConfigAvailable: full.isConfigAvailable,
          isProtectedByTrustableCandidate: entry.source == .user
            && protectedCandidateNames.contains(entry.name),
          priority: configSnapshot.resolveRoleFallbackPriority(
            for: entry.name, workspaceId: context.workspaceId),
          l10n: l10n))
    }

    let absentNames = HarnessCatalogPresentation.absentTrustNames(
      kind: .role, full: full, configSnapshot: configSnapshot)
    if !absentNames.isEmpty {
      kinds.append(.sectionHeader)
      items.append(
        PaletteModel.RowItem(
          label: l10n.string(.settingsHarnessCatAbsentSection),
          chevron: false, enabled: false, sectionHeader: true))
      for name in absentNames {
        kinds.append(.absentTrust(name))
        items.append(makeAbsentTrustRow(name: name, l10n: l10n))
      }
    }

    if full.roles.isEmpty && absentNames.isEmpty {
      let userRolesPath = HarnessSettingsContext.abbreviateHomePath(
        context.userRoot.appendingPathComponent("roles").path)
      kinds.append(.empty)
      items.append(
        PaletteModel.RowItem(
          label: l10n.format(.settingsHarnessRoleEmpty, userRolesPath), enabled: false))
    }

    return CatalogBuildResult(kinds: kinds, items: items)
  }

  static func buildAssignmentsList(
    full: HarnessCatalogFullView,
    configSnapshot: HarnessConfigSnapshot,
    context: HarnessSettingsContext,
    overviewError: String?,
    l10n: LocalizationStore
  ) -> AssignmentListBuildResult {
    var result = AssignmentListBuildResult()

    appendAssignmentListBanners(
      full: full, context: context, overviewError: overviewError, l10n: l10n, into: &result)

    let skippedSet = Set(full.skippedRepositoryRoles)
    let catalogNames = Array(
      Set(full.roles.map(\.name)).union(skippedSet)
        .filter { HarnessCatalogIdentifier.isValidRoleName($0) }
    )
    .sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    let savedNames = Set(configSnapshot.fallback.globalRoleChains.keys)
      .union((configSnapshot.fallback.workspaceRoleChains[context.workspaceId] ?? [:]).keys)
    let outsideNames =
      savedNames
      .subtracting(catalogNames)
      .sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }

    let rowCtx = AssignmentRowContext(
      full: full, configSnapshot: configSnapshot,
      workspaceId: context.workspaceId, l10n: l10n)
    appendAssignmentSection(
      titleKey: .settingsHarnessRoleSecCatalog, names: catalogNames,
      skippedSet: skippedSet, ctx: rowCtx, into: &result)
    appendAssignmentSection(
      titleKey: .settingsHarnessRoleSecOutside, names: outsideNames,
      skippedSet: [], ctx: rowCtx, into: &result)

    if catalogNames.isEmpty && outsideNames.isEmpty {
      result.kinds.append(.empty)
      result.items.append(
        PaletteModel.RowItem(
          label: l10n.string(.settingsHarnessRoleAssignEmpty), enabled: false))
    }
    return result
  }
}

extension HarnessRoleRows {
  private static func appendAssignmentListBanners(
    full: HarnessCatalogFullView,
    context: HarnessSettingsContext,
    overviewError: String?,
    l10n: LocalizationStore,
    into result: inout AssignmentListBuildResult
  ) {
    if let overviewError {
      result.kinds.append(.banner)
      result.items.append(PaletteModel.RowItem(label: overviewError, enabled: false, failure: true))
    }
    if !full.isConfigAvailable {
      result.kinds.append(.banner)
      result.items.append(
        PaletteModel.RowItem(
          label: l10n.string(.settingsHarnessRoleDbUnavail), enabled: false, failure: true))
    }
    let isIncomplete =
      context.repositoryTarget == nil || full.repositoryRolesIncomplete || full.userRolesIncomplete
      || full.repositoryRolesContentIncomplete
    if isIncomplete {
      result.kinds.append(.banner)
      result.items.append(
        PaletteModel.RowItem(
          label: l10n.string(.settingsHarnessRoleAssignIncomp), enabled: false))
    }
  }

  private static func appendAssignmentSection(
    titleKey: L10nKey,
    names: [String],
    skippedSet: Set<String>,
    ctx: AssignmentRowContext,
    into result: inout AssignmentListBuildResult
  ) {
    guard !names.isEmpty else { return }
    result.kinds.append(.sectionHeader)
    result.items.append(
      PaletteModel.RowItem(
        label: ctx.l10n.string(titleKey), chevron: false, enabled: false, sectionHeader: true))
    for name in names {
      result.kinds.append(.roleName(name))
      result.items.append(
        makeAssignmentListRow(name: name, isSkipped: skippedSet.contains(name), ctx: ctx))
    }
  }

  private static func makeCatalogRoleRow(
    entry: HarnessRoleCatalogEntry,
    isConfigAvailable: Bool,
    isProtectedByTrustableCandidate: Bool,
    priority: HarnessResolvedRoleFallbackPriority,
    l10n: LocalizationStore
  ) -> PaletteModel.RowItem {
    let badge = HarnessCatalogEntryBadge.classify(
      role: entry, isConfigAvailable: isConfigAvailable)
    let safeName = HarnessCatalogPresentation.safeDisplayName(entry.name)
    let meta = HarnessCatalogPresentation.listMeta(
      source: entry.source, badge: badge, overrideStatus: entry.overrideStatus,
      isProtectedByTrustableCandidate: isProtectedByTrustableCandidate, l10n: l10n)
    let assignmentSummary: String? =
      isConfigAvailable && HarnessCatalogIdentifier.isValidRoleName(entry.name)
      ? HarnessCatalogPresentation.formatRolePriority(priority, l10n: l10n)
      : nil
    let content = HarnessCatalogRowContent(
      leading: AnyView(
        MarkGlyph(kind: badge.glyphKind, width: badge.glyphWidth, color: badge.glyphColor)),
      title: safeName,
      showsOverrideArrow: entry.overrideStatus == .overridesUser,
      meta: meta,
      trailingMeta: assignmentSummary,
      showsChevron: true)
    return PaletteModel.RowItem(
      label: safeName, chevron: true, enabled: true,
      dimmed: entry.overrideStatus == .overriddenByRepository,
      customContent: AnyView(content))
  }

  private static func makeAbsentTrustRow(
    name: String, l10n: LocalizationStore
  ) -> PaletteModel.RowItem {
    let safeName = HarnessCatalogPresentation.safeDisplayName(name)
    let badge = HarnessCatalogEntryBadge.absentTrust
    let content = HarnessCatalogRowContent(
      leading: AnyView(
        MarkGlyph(kind: badge.glyphKind, width: badge.glyphWidth, color: badge.glyphColor)),
      title: safeName,
      meta: l10n.string(badge.listStatusKey),
      showsChevron: true)
    return PaletteModel.RowItem(
      label: safeName, chevron: true, enabled: true, customContent: AnyView(content))
  }

  private static func makeAssignmentListRow(
    name: String,
    isSkipped: Bool,
    ctx: AssignmentRowContext
  ) -> PaletteModel.RowItem {
    let safeName = HarnessCatalogPresentation.safeDisplayName(name)
    let resolved: HarnessResolvedRoleFallbackPriority? =
      ctx.full.isConfigAvailable
      ? ctx.configSnapshot.resolveRoleFallbackPriority(for: name, workspaceId: ctx.workspaceId)
      : nil
    let leading = resolved.map { assignmentLeadingDot(source: $0.source) }
    let summary = resolved.map {
      HarnessCatalogPresentation.formatRolePriority($0, l10n: ctx.l10n)
    }
    let note = assignmentRowNote(
      name: name, resolved: resolved, isSkipped: isSkipped, ctx: ctx)
    let content = HarnessCatalogRowContent(
      leading: leading,
      title: safeName, meta: summary, trailingMeta: note, showsChevron: true,
      isEnabled: ctx.full.isConfigAvailable)
    return PaletteModel.RowItem(
      label: safeName, chevron: true, enabled: ctx.full.isConfigAvailable,
      customContent: AnyView(content))
  }

  private static func assignmentLeadingDot(source: HarnessFallbackPrioritySource) -> AnyView {
    switch source {
    case .workspaceOverride:
      AnyView(Circle().fill(Color.theme.accentPrimary).frame(width: 6, height: 6))
    case .global:
      AnyView(Circle().fill(Color.theme.textSecondary).frame(width: 6, height: 6))
    case .inheritedGlobalFallback, .unset:
      AnyView(
        Circle().strokeBorder(Color.theme.textMuted, lineWidth: 1.2).frame(width: 6, height: 6))
    }
  }

  private static func assignmentRowNote(
    name: String,
    resolved: HarnessResolvedRoleFallbackPriority?,
    isSkipped: Bool,
    ctx: AssignmentRowContext
  ) -> String? {
    var parts: [String] = []
    if let resolved {
      switch resolved.source {
      case .workspaceOverride:
        parts.append(ctx.l10n.string(.settingsHarnessRoleWsOverride))
      case .global:
        parts.append(ctx.l10n.string(.settingsHarnessRoleGlobalLabel))
      case .inheritedGlobalFallback, .unset:
        break
      }
    }
    let matching = ctx.full.roles.filter { $0.name == name }
    if isSkipped && matching.isEmpty {
      parts.append(ctx.l10n.string(.settingsHarnessRoleSkippedNote))
    } else if !matching.isEmpty, !matching.contains(where: \.isActive) {
      if matching.contains(where: \.canTrust) {
        parts.append(ctx.l10n.string(.settingsHarnessCatStatusUntrusted))
      } else if matching.contains(where: { $0.validity == .invalid }) {
        parts.append(ctx.l10n.string(.settingsHarnessCatStatusInvalid))
      }
    }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }
}
