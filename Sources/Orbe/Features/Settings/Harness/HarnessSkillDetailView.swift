import SwiftUI

/// スキル詳細確認面の表示データ。
struct HarnessSkillDetailModel {
  let entry: HarnessSkillCatalogEntry
  let trustedDigest: String?
  let isConfigAvailable: Bool
  let canInsertIntoComposer: Bool
  let errorMessage: String?
  let badge: HarnessCatalogEntryBadge
  let descriptionPreview: HarnessSettingsContext.UntrustedDisplayPreview?
  let bodyPreview: HarnessSettingsContext.UntrustedDisplayPreview?

  init(
    entry: HarnessSkillCatalogEntry,
    trustedDigest: String?,
    isConfigAvailable: Bool,
    canInsertIntoComposer: Bool,
    errorMessage: String?
  ) {
    let repoBlocked = !isConfigAvailable && entry.source == .repository
    self.entry = entry
    self.trustedDigest = repoBlocked ? nil : trustedDigest
    self.isConfigAvailable = isConfigAvailable
    self.canInsertIntoComposer = canInsertIntoComposer
    self.errorMessage = errorMessage
    self.badge = HarnessCatalogEntryBadge.classify(
      skill: entry, isConfigAvailable: isConfigAvailable)
    self.descriptionPreview = entry.description.map {
      HarnessSettingsContext.formatForUntrustedDisplay(
        $0, maxScalars: HarnessCatalogPresentation.maxDescriptionDisplayScalars)
    }
    self.bodyPreview = entry.body.map { HarnessSettingsContext.formatForUntrustedDisplay($0) }
  }

  var isRepoBlockedByDb: Bool { !isConfigAvailable && entry.source == .repository }
  var loadedDigest: String? { isRepoBlockedByDb ? nil : entry.digestSHA256 }
  var canTrust: Bool { isConfigAvailable && entry.canTrust }
  var canRevoke: Bool { isConfigAvailable && entry.source == .repository && trustedDigest != nil }
  var canInsert: Bool { !isRepoBlockedByDb && entry.isActive && canInsertIntoComposer }
  var hasHiddenCharacters: Bool {
    (descriptionPreview?.containsHiddenCharacters ?? false)
      || (bodyPreview?.containsHiddenCharacters ?? false)
  }
}

/// スキル詳細確認・SHA-256 照合・本文プレビュー・信頼制御・入力欄挿入ビュー。
struct HarnessSkillDetailView: View {
  let model: HarnessSkillDetailModel
  let onTrust: () -> Void
  let onInsert: () -> Void
  let onRevoke: () -> Void
  let onCopyRawBody: (String) -> Void

  @Environment(\.localization) private var l10n

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Space.beat) {
      topBanners
      headerSection
      if model.entry.source == .repository {
        HarnessCatalogDigestCard(
          digestLabel: l10n.string(.settingsHarnessSkillDigestLabel),
          loadedDigest: model.loadedDigest,
          recordedDigest: model.trustedDigest,
          footnote: l10n.string(.settingsHarnessSkillDigestNote))
      }
      HarnessCatalogDiagnosticsCard(diagnostics: model.entry.diagnostics)
      if let rawBody = model.entry.body, let bodyPreview = model.bodyPreview {
        HarnessUntrustedBodyPreview(
          rawBody: rawBody,
          bodyPreview: bodyPreview,
          hasHiddenCharacters: model.hasHiddenCharacters,
          resetKey:
            "\(model.entry.source.rawValue):\(model.entry.name):\(model.loadedDigest ?? "")",
          onCopyRawBody: onCopyRawBody)
      }
      if model.canTrust || model.canInsert || model.canRevoke {
        actionRow
      }
    }
    .padding(.horizontal, Theme.Space.bar)
    .padding(.top, Theme.Space.beat)
    .padding(.bottom, Theme.Space.bar)
  }

  @ViewBuilder private var topBanners: some View {
    if model.isRepoBlockedByDb {
      HarnessSettingsBanner(
        style: .danger, message: l10n.string(.settingsHarnessSkillDbUnavail))
    }
    if let errorMessage = model.errorMessage {
      HarnessSettingsBanner(style: .danger, message: errorMessage)
    }
    if model.entry.overrideStatus == .overrideCandidate {
      HarnessSettingsBanner(
        style: .warning, message: l10n.string(.settingsHarnessSkillOverrideWarn))
    }
    if model.entry.overrideStatus == .overriddenByRepository {
      Text(l10n.string(.settingsHarnessSkillOverridden))
        .font(Font.theme.bodySmall)
        .foregroundStyle(Color.theme.textMuted)
        .padding(.vertical, Theme.Space.step)
        .padding(.horizontal, Theme.Space.beat)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.md).fill(Color.theme.bgSunken))
        .overlay(
          RoundedRectangle(cornerRadius: Theme.Radius.md)
            .strokeBorder(Color.theme.surface1, lineWidth: Theme.Stroke.hairline))
    }
  }

  private var headerSection: some View {
    let safeName = HarnessCatalogPresentation.safeDisplayName(model.entry.name)
    return VStack(alignment: .leading, spacing: Theme.Space.tick) {
      HStack(spacing: Theme.Space.step) {
        Text("/\(safeName)")
          .font(Font.theme.labelStrong)
          .foregroundStyle(Color.theme.textPrimary)
          .lineLimit(1)
          .truncationMode(.tail)
        HarnessCatalogLayerPill(source: model.entry.source)
        HarnessCatalogBadgeView(badge: model.badge)
        Spacer(minLength: 0)
      }
      if let desc = model.descriptionPreview, !desc.text.isEmpty {
        Text(desc.text)
          .font(Font.theme.bodySmall)
          .foregroundStyle(Color.theme.textSecondary)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
      }
      if model.entry.body == nil, model.descriptionPreview?.containsHiddenCharacters == true {
        HarnessSettingsBanner(
          style: .warning, message: l10n.string(.settingsHarnessCatHiddenWarn))
      }
      Text(HarnessSettingsContext.abbreviateHomePath(model.entry.directoryPath))
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)
        .lineLimit(1)
        .truncationMode(.middle)
        .textSelection(.enabled)
    }
  }

  private var actionRow: some View {
    HStack(spacing: Theme.Space.step) {
      if model.canTrust {
        Button(l10n.string(.settingsHarnessSharedActionTrust), action: onTrust)
          .buttonStyle(DSPrimaryButtonStyle())
      }
      if model.canInsert {
        Button(l10n.string(.settingsHarnessSkillActionInsert), action: onInsert)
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

/// スキル一覧面の行種別・行生成補助。
enum HarnessSkillRows {
  enum RowKind: Equatable {
    case banner
    case sectionHeader
    case skill(HarnessSkillIdentity)
    case absentTrust(String)
    case empty
  }

  struct BuildResult {
    let kinds: [RowKind]
    let items: [PaletteModel.RowItem]
  }

  static func buildList(
    full: HarnessCatalogFullView,
    configSnapshot: HarnessConfigSnapshot,
    context: HarnessSettingsContext,
    overviewError: String?,
    l10n: LocalizationStore
  ) -> BuildResult {
    var kinds: [RowKind] = []
    var items: [PaletteModel.RowItem] = []

    let warnings = HarnessCatalogPresentation.buildCatalogWarningItems(
      layerKind: .skills, full: full, context: context, overviewError: overviewError, l10n: l10n)
    for item in warnings {
      kinds.append(.banner)
      items.append(item)
    }

    for entry in full.skills {
      kinds.append(.skill(entry.identity))
      items.append(
        makeSkillRow(entry: entry, isConfigAvailable: full.isConfigAvailable, l10n: l10n))
    }

    let absentNames = HarnessCatalogPresentation.absentTrustNames(
      kind: .skill, full: full, configSnapshot: configSnapshot)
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

    if full.skills.isEmpty && absentNames.isEmpty {
      let userSkillsPath = HarnessSettingsContext.abbreviateHomePath(
        context.userRoot.appendingPathComponent("skills").path)
      kinds.append(.empty)
      items.append(
        PaletteModel.RowItem(
          label: l10n.format(.settingsHarnessSkillEmpty, userSkillsPath), enabled: false))
    }

    return BuildResult(kinds: kinds, items: items)
  }

  private static func makeSkillRow(
    entry: HarnessSkillCatalogEntry,
    isConfigAvailable: Bool,
    l10n: LocalizationStore
  ) -> PaletteModel.RowItem {
    let badge = HarnessCatalogEntryBadge.classify(
      skill: entry, isConfigAvailable: isConfigAvailable)
    let safeName = HarnessCatalogPresentation.safeDisplayName(entry.name)
    let meta = HarnessCatalogPresentation.listMeta(
      source: entry.source, badge: badge, overrideStatus: entry.overrideStatus, l10n: l10n)
    let content = HarnessCatalogRowContent(
      leading: AnyView(
        MarkGlyph(kind: badge.glyphKind, width: badge.glyphWidth, color: badge.glyphColor)),
      title: "/\(safeName)",
      showsOverrideArrow: entry.overrideStatus == .overridesUser,
      meta: meta,
      showsChevron: true)
    return PaletteModel.RowItem(
      label: "/\(safeName)",
      chevron: true,
      enabled: true,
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
      title: "/\(safeName)",
      meta: l10n.string(badge.listStatusKey),
      showsChevron: true)
    return PaletteModel.RowItem(
      label: "/\(safeName)",
      chevron: true,
      enabled: true,
      customContent: AnyView(content))
  }
}
