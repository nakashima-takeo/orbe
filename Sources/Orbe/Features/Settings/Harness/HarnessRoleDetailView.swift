import SwiftUI

/// 役割詳細確認面の表示データ。
struct HarnessRoleDetailModel {
  let entry: HarnessRoleCatalogEntry
  let trustedDigest: String?
  /// 設定 DB が使えないときは nil。
  let priority: HarnessResolvedRoleFallbackPriority?
  let isConfigAvailable: Bool
  let errorMessage: String?
  let badge: HarnessCatalogEntryBadge
  let descriptionDisplay: HarnessCatalogDescriptionDisplay?
  let bodyPreview: HarnessTextSanitizer.UntrustedDisplayPreview?

  init(
    entry: HarnessRoleCatalogEntry,
    trustedDigest: String?,
    priority: HarnessResolvedRoleFallbackPriority?,
    isConfigAvailable: Bool,
    errorMessage: String?
  ) {
    let repoBlocked = !isConfigAvailable && entry.source == .repository
    self.entry = entry
    self.trustedDigest = repoBlocked ? nil : trustedDigest
    self.priority = isConfigAvailable ? priority : nil
    self.isConfigAvailable = isConfigAvailable
    self.errorMessage = errorMessage
    self.badge = HarnessCatalogEntryBadge.classify(
      role: entry, isConfigAvailable: isConfigAvailable)
    self.descriptionDisplay = entry.description.map(HarnessCatalogDescriptionDisplay.init(raw:))
    self.bodyPreview = entry.body.map { HarnessTextSanitizer.formatForUntrustedDisplay($0) }
  }

  var isRepoBlockedByDb: Bool { !isConfigAvailable && entry.source == .repository }
  var loadedDigest: String? { isRepoBlockedByDb ? nil : entry.digestSHA256 }
  var canTrust: Bool { isConfigAvailable && entry.canTrust }
  var canRevoke: Bool { isConfigAvailable && entry.source == .repository && trustedDigest != nil }
  var hasValidRoleName: Bool { HarnessCatalogIdentifier.isValidRoleName(entry.name) }
  var canEditAssignment: Bool { isConfigAvailable && hasValidRoleName }

  var detailHintKey: L10nKey {
    switch (canTrust, canEditAssignment, canRevoke) {
    case (true, true, true): .settingsHarnessRoleHintTrustBoth
    case (true, true, false): .settingsHarnessRoleHintTrustAssn
    case (true, false, true): .settingsHarnessSharedDetailHintBoth
    case (true, false, false): .settingsHarnessSharedDetailHintTrustOnly
    case (false, true, true): .settingsHarnessRoleHintAssignRev
    case (false, true, false): .settingsHarnessRoleHintAssign
    case (false, false, true): .settingsHarnessSharedDetailHintRevoke
    case (false, false, false): .settingsHarnessSharedDetailHintBackOnly
    }
  }
}

/// 役割詳細確認・SHA-256 照合・参照権限（解決/保留）・現在割り当て・本文プレビュービュー。
struct HarnessRoleDetailView: View {
  let model: HarnessRoleDetailModel
  let onTrust: () -> Void
  let onRevoke: () -> Void
  let onOpenAssignment: () -> Void
  let onCopyRawText: (String) -> Void

  @Environment(\.localization) private var l10n

  private var resetKey: String {
    "\(model.entry.source.rawValue):\(model.entry.name):\(model.loadedDigest ?? "")"
  }

  private var dbUnavailableMessage: String? {
    if model.isRepoBlockedByDb {
      return l10n.string(.settingsHarnessRoleDbUnavail)
    }
    if !model.isConfigAvailable && model.hasValidRoleName {
      return l10n.string(.settingsHarnessRoleAssignDbUnavail)
    }
    return nil
  }

  var body: some View {
    let safeName = HarnessCatalogPresentation.safeDisplayName(model.entry.name)
    VStack(alignment: .leading, spacing: Theme.Space.beat) {
      HarnessCatalogDetailBanners(
        dbUnavailableMessage: dbUnavailableMessage,
        errorMessage: model.errorMessage,
        overrideWarningMessage: model.canTrust && model.entry.overrideStatus == .overrideCandidate
          ? l10n.string(.settingsHarnessRoleOverrideWarn) : nil,
        overriddenMessage: model.entry.overrideStatus == .overriddenByRepository
          ? l10n.string(.settingsHarnessRoleOverridden) : nil)
      HarnessCatalogDetailHeader(
        title: safeName,
        source: model.entry.source,
        badge: model.badge,
        descriptionDisplay: model.descriptionDisplay,
        path: model.entry.filePath,
        resetKey: resetKey,
        onCopyRawText: onCopyRawText)
      if model.entry.source == .repository {
        HarnessCatalogDigestCard(
          digestLabel: l10n.string(.settingsHarnessRoleDigestLabel),
          loadedDigest: model.loadedDigest,
          recordedDigest: model.trustedDigest,
          footnote: l10n.string(.settingsHarnessRoleDigestNote))
      }
      HarnessCatalogDiagnosticsCard(diagnostics: model.entry.diagnostics)
      if model.entry.body != nil {
        referencesCard
      }
      if model.hasValidRoleName {
        assignmentCard
      }
      if let rawBody = model.entry.body, let bodyPreview = model.bodyPreview {
        HarnessUntrustedBodyPreview(
          rawBody: rawBody,
          bodyPreview: bodyPreview,
          resetKey: resetKey,
          onCopyRawBody: onCopyRawText)
      }
      if model.canTrust || model.canRevoke {
        actionRow
      }
    }
    .padding(.horizontal, Theme.Space.bar)
    .padding(.top, Theme.Space.beat)
    .padding(.bottom, Theme.Space.bar)
  }

  private var referencesCard: some View {
    let hasSkills = !model.entry.resolvedSkills.isEmpty || !model.entry.heldSkills.isEmpty
    let hasRoles = !model.entry.resolvedRoles.isEmpty || !model.entry.heldRoles.isEmpty
    return VStack(alignment: .leading, spacing: Theme.Space.note) {
      Text(l10n.string(.settingsHarnessRoleRefsTitle))
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)
      if !hasSkills && !hasRoles {
        let emptyKey: L10nKey =
          model.entry.allowedSkillNames.isEmpty && model.entry.allowedRoleNames.isEmpty
          ? .settingsHarnessRoleRefsEmpty
          : .settingsHarnessRoleRefsUnresolved
        Text(l10n.string(emptyKey))
          .font(Font.theme.bodySmall)
          .foregroundStyle(Color.theme.textMuted)
          .fixedSize(horizontal: false, vertical: true)
      } else {
        if hasSkills {
          referenceGroup(
            title: l10n.string(.settingsHarnessRoleRefsSkills),
            prefix: "/",
            resolved: model.entry.resolvedSkills,
            held: model.entry.heldSkills)
        }
        if hasRoles {
          referenceGroup(
            title: l10n.string(.settingsHarnessRoleRefsRoles),
            prefix: "",
            resolved: model.entry.resolvedRoles,
            held: model.entry.heldRoles)
        }
      }
    }
    .padding(.vertical, Theme.Space.step)
    .padding(.horizontal, Theme.Space.beat)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: Theme.Radius.md).fill(Color.theme.bgSunken))
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Radius.md)
        .strokeBorder(Color.theme.surface1, lineWidth: Theme.Stroke.hairline))
  }

  private func referenceGroup(
    title: String,
    prefix: String,
    resolved: [HarnessResolvedReference],
    held: [HarnessHeldReference]
  ) -> some View {
    VStack(alignment: .leading, spacing: Theme.Space.tick) {
      Text(title)
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textSecondary)
      ForEach(Array(resolved.enumerated()), id: \.offset) { _, ref in
        HStack(spacing: Theme.Space.step) {
          MarkGlyph(kind: .success, width: 9, color: Color.theme.success)
          Text("\(prefix)\(HarnessCatalogPresentation.safeDisplayName(ref.name))")
            .font(Font.theme.codeSmall)
            .foregroundStyle(Color.theme.textPrimary)
          Text(HarnessCatalogPresentation.layerLabel(ref.source, l10n: l10n))
            .font(Font.theme.meta)
            .foregroundStyle(Color.theme.textMuted)
          Spacer(minLength: 0)
        }
      }
      ForEach(Array(held.enumerated()), id: \.offset) { _, ref in
        HStack(alignment: .top, spacing: Theme.Space.step) {
          MarkGlyph(kind: .warning, width: 10, color: Color.theme.stateWaiting)
            .padding(.top, 2)
          Text("\(prefix)\(HarnessCatalogPresentation.safeDisplayName(ref.name))")
            .font(Font.theme.codeSmall)
            .foregroundStyle(Color.theme.textPrimary)
          Text(HarnessCatalogPresentation.holdReasonLabel(ref.reason, l10n: l10n))
            .font(Font.theme.meta)
            .foregroundStyle(Color.theme.stateWaiting)
            .fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 0)
        }
      }
    }
  }

  private var assignmentCard: some View {
    VStack(alignment: .leading, spacing: Theme.Space.note) {
      HStack(spacing: Theme.Space.step) {
        Text(l10n.string(.settingsHarnessRoleAssignCard))
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
        Spacer(minLength: 0)
        if model.canEditAssignment {
          Button(l10n.string(.settingsHarnessRoleActionAssign), action: onOpenAssignment)
            .buttonStyle(DSSecondaryButtonStyle())
        }
      }
      if let priority = model.priority {
        Grid(
          alignment: .leadingFirstTextBaseline,
          horizontalSpacing: Theme.Space.beat, verticalSpacing: Theme.Space.tick
        ) {
          assignmentSummaryRow(
            label: l10n.string(.settingsHarnessRoleEffective),
            value: HarnessCatalogPresentation.formatRolePriority(priority, l10n: l10n))
          assignmentSummaryRow(
            label: l10n.string(.settingsHarnessRoleGlobalLabel),
            value: HarnessCatalogPresentation.formatRoleChain(
              priority.globalRoleChain, l10n: l10n))
          assignmentSummaryRow(
            label: l10n.string(.settingsHarnessRoleWsLabel),
            value: priority.workspaceRoleOverride.map {
              HarnessCatalogPresentation.formatRoleChain($0, l10n: l10n)
            } ?? l10n.string(.settingsHarnessRoleInheritGlobal))
        }
      } else {
        Text(l10n.string(.settingsHarnessRoleAssignDbUnavail))
          .font(Font.theme.bodySmall)
          .foregroundStyle(Color.theme.textMuted)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(.vertical, Theme.Space.step)
    .padding(.horizontal, Theme.Space.beat)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: Theme.Radius.md).fill(Color.theme.bgSunken))
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Radius.md)
        .strokeBorder(Color.theme.surface1, lineWidth: Theme.Stroke.hairline))
  }

  private func assignmentSummaryRow(label: String, value: String) -> some View {
    GridRow {
      Text(label)
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)
      Text(value)
        .font(Font.theme.codeSmall)
        .foregroundStyle(Color.theme.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private var actionRow: some View {
    HStack(spacing: Theme.Space.step) {
      if model.canTrust {
        Button(l10n.string(.settingsHarnessSharedActionTrust), action: onTrust)
          .buttonStyle(DSPrimaryButtonStyle())
      }
      if model.canRevoke {
        Button(l10n.string(.settingsHarnessSharedActionRevoke), action: onRevoke)
          .buttonStyle(DSSecondaryButtonStyle())
      }
      Spacer(minLength: 0)
    }
  }
}
