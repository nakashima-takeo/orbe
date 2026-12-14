import SwiftUI

/// 詳細画面の説明文表示データ。表示用プレビューと実行時システムプロンプトへ注入される実効説明を保持する。
struct HarnessCatalogDescriptionDisplay: Equatable, Sendable {
  let raw: String
  let rawPreview: HarnessSettingsContext.UntrustedDisplayPreview
  let effectivePreview: HarnessSettingsContext.UntrustedDisplayPreview

  init(raw: String) {
    self.raw = raw
    self.rawPreview = HarnessSettingsContext.formatForUntrustedDisplay(
      raw, maxScalars: HarnessCatalogPresentation.maxDescriptionDisplayScalars)
    let effective = HarnessPromptComposer.sanitizeDescription(raw)
    self.effectivePreview = HarnessSettingsContext.formatForUntrustedDisplay(
      effective, maxScalars: HarnessCatalogPresentation.maxEffectiveDescriptionDisplayScalars)
  }

  var hasHiddenCharacters: Bool {
    rawPreview.containsHiddenCharacters || effectivePreview.containsHiddenCharacters
  }

  var needsEffectivePreview: Bool {
    rawPreview.truncated || hasHiddenCharacters || effectivePreview.text != rawPreview.text
  }

  var hasVisibleContent: Bool {
    !rawPreview.text.isEmpty || hasHiddenCharacters || rawPreview.truncated || needsEffectivePreview
  }
}

/// スキル・役割詳細画面の上部バナー群（DB 利用不可・操作エラー・上書き警告・上書き済み注記）。
struct HarnessCatalogDetailBanners: View {
  let dbUnavailableMessage: String?
  let errorMessage: String?
  let overrideWarningMessage: String?
  let overriddenMessage: String?

  var body: some View {
    if let dbUnavailableMessage {
      HarnessSettingsBanner(style: .danger, message: dbUnavailableMessage)
    }
    if let errorMessage {
      HarnessSettingsBanner(style: .danger, message: errorMessage)
    }
    if let overrideWarningMessage {
      HarnessSettingsBanner(style: .warning, message: overrideWarningMessage)
    }
    if let overriddenMessage {
      Text(overriddenMessage)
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
}

/// スキル・役割詳細画面の共通ヘッダ（タイトル・層/状態バッジ・未信頼説明文検証・パス表示）。
struct HarnessCatalogDetailHeader: View {
  let title: String
  let source: HarnessRoleSource
  let badge: HarnessCatalogEntryBadge
  let descriptionDisplay: HarnessCatalogDescriptionDisplay?
  let path: String
  let resetKey: String
  let onCopyRawText: (String) -> Void

  @Environment(\.localization) private var l10n
  @State private var copiedDescription = false
  @State private var rawDescriptionExpanded = false

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Space.tick) {
      HStack(spacing: Theme.Space.step) {
        Text(title)
          .font(Font.theme.labelStrong)
          .foregroundStyle(Color.theme.textPrimary)
          .lineLimit(1)
          .truncationMode(.tail)
        HarnessCatalogLayerPill(source: source)
        HarnessCatalogBadgeView(badge: badge)
        Spacer(minLength: 0)
      }
      if let desc = descriptionDisplay, desc.hasVisibleContent {
        descriptionSection(desc)
      }
      Text(HarnessSettingsContext.abbreviateHomePath(path))
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)
        .lineLimit(1)
        .truncationMode(.middle)
        .textSelection(.enabled)
    }
    .onChange(of: resetKey) {
      copiedDescription = false
      rawDescriptionExpanded = false
    }
  }

  private func descriptionSection(_ desc: HarnessCatalogDescriptionDisplay) -> some View {
    VStack(alignment: .leading, spacing: Theme.Space.note) {
      if desc.needsEffectivePreview {
        if desc.hasHiddenCharacters {
          HarnessSettingsBanner(
            style: .warning, message: l10n.string(.settingsHarnessCatHiddenWarn))
        }
        if desc.rawPreview.truncated {
          HarnessSettingsBanner(
            style: .warning, message: l10n.string(.settingsHarnessCatDescTruncWarn))
        }
        effectiveDescriptionCard(desc)
        if !desc.rawPreview.text.isEmpty {
          VStack(alignment: .leading, spacing: Theme.Space.tick) {
            Text(desc.rawPreview.text)
              .font(Font.theme.bodySmall)
              .foregroundStyle(Color.theme.textSecondary)
              .lineLimit(rawDescriptionExpanded ? nil : 5)
              .truncationMode(.tail)
              .textSelection(.enabled)
              .fixedSize(horizontal: false, vertical: true)
            Button {
              rawDescriptionExpanded.toggle()
            } label: {
              Text(
                l10n.string(
                  rawDescriptionExpanded
                    ? .settingsHarnessCatDescCollapseRaw : .settingsHarnessCatDescExpandRaw)
              )
              .font(Font.theme.codeSmall)
              .foregroundStyle(Color.theme.accentPrimary)
            }
            .buttonStyle(.plain)
            .fixedSize()
          }
        }
      } else if !desc.rawPreview.text.isEmpty {
        Text(desc.rawPreview.text)
          .font(Font.theme.bodySmall)
          .foregroundStyle(Color.theme.textSecondary)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  private func effectiveDescriptionCard(_ desc: HarnessCatalogDescriptionDisplay) -> some View {
    VStack(alignment: .leading, spacing: Theme.Space.note) {
      HStack(spacing: Theme.Space.step) {
        Text(l10n.string(.settingsHarnessCatEffectiveDescTitle))
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
        Button {
          onCopyRawText(desc.raw)
          copiedDescription = true
        } label: {
          HStack(spacing: Theme.Space.tick) {
            if copiedDescription {
              MarkGlyph(kind: .success, width: 9, color: Color.theme.success)
            }
            Text(
              l10n.string(
                copiedDescription
                  ? .settingsHarnessSharedCopiedRaw : .settingsHarnessCatCopyRawDesc))
          }
          .font(Font.theme.codeSmall)
          .foregroundStyle(copiedDescription ? Color.theme.success : Color.theme.accentPrimary)
        }
        .buttonStyle(.plain)
        .fixedSize()
      }
      if desc.effectivePreview.text.isEmpty {
        Text(l10n.string(.settingsHarnessCatEffectiveDescEmpty))
          .font(Font.theme.codeSmall)
          .foregroundStyle(Color.theme.textMuted)
          .fixedSize(horizontal: false, vertical: true)
      } else {
        Text(desc.effectivePreview.text)
          .font(Font.theme.codeSmall)
          .foregroundStyle(Color.theme.textSecondary)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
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
}
