import SwiftUI

/// スキル・役割一覧および割り当て編集用のカスタム行コンテンツ。
/// 非活性行でもアイコン・補足・シェブロンを落とさず、本ビュー側で淡色化し `PaletteCard` 側でタップ遮断する。
struct HarnessCatalogRowContent: View {
  let leading: AnyView?
  let title: String
  var showsOverrideArrow = false
  var meta: String?
  var trailingMeta: String?
  var inherited = false
  var showsChevron = true
  var isEnabled = true

  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      if let leading {
        leading
          .frame(width: 12, alignment: .center)
      }
      fontResolver.text(title, base: Theme.Typography.workspaceName)
        .font(Font.theme.workspaceName)
        .foregroundStyle(inherited ? Color.theme.textMuted : Color.theme.textPrimary)
        .lineLimit(1)
        .layoutPriority(1)
      if showsOverrideArrow {
        MarkGlyph(kind: .arrowUp, width: 8, color: Color.theme.accentBright)
      }
      if let meta, !meta.isEmpty {
        fontResolver.text(meta, base: Theme.Typography.meta)
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
          .truncationMode(.tail)
      }
      Spacer(minLength: Theme.Space.tick)
      if let trailingMeta, !trailingMeta.isEmpty {
        fontResolver.text(trailingMeta, base: Theme.Typography.meta)
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
          .truncationMode(.tail)
      }
      if showsChevron {
        Text("›")
          .font(Font.theme.workspaceName)
          .foregroundStyle(Color.theme.textMuted)
      }
    }
    .opacity(isEnabled ? 1 : Theme.Opacity.disabled)
  }
}

/// カタログエントリの状態バッジ。`.activeOverriding` は上書き `↑` 印を併記する。
struct HarnessCatalogBadgeView: View {
  let badge: HarnessCatalogEntryBadge
  @Environment(\.localization) private var l10n

  var body: some View {
    HStack(spacing: Theme.Space.tick) {
      if badge == .activeOverriding {
        MarkGlyph(kind: .arrowUp, width: 7, color: badge.badgeForeground)
      }
      Text(l10n.string(badge.badgeLabelKey))
    }
    .font(Font.theme.meta)
    .foregroundStyle(badge.badgeForeground)
    .lineLimit(1)
    .fixedSize()
    .padding(.horizontal, Theme.Space.note)
    .padding(.vertical, Theme.Space.hair)
    .background(RoundedRectangle(cornerRadius: Theme.Radius.sm).fill(badge.badgeBackground))
  }
}

/// 所属層バッジ（リポジトリ / ユーザー）。
struct HarnessCatalogLayerPill: View {
  let source: HarnessRoleSource
  @Environment(\.localization) private var l10n

  var body: some View {
    Text(HarnessCatalogPresentation.layerLabel(source, l10n: l10n))
      .font(Font.theme.meta)
      .foregroundStyle(Color.theme.textSecondary)
      .lineLimit(1)
      .fixedSize()
      .padding(.horizontal, Theme.Space.note)
      .padding(.vertical, Theme.Space.hair)
      .background(
        RoundedRectangle(cornerRadius: Theme.Radius.sm).fill(Color.theme.plainPillFill))
  }
}

/// SHA-256 64 桁完全表示カード（記録済みダイジェスト並記・算出不可注記・変更失効注記）。
struct HarnessCatalogDigestCard: View {
  let digestLabel: String
  let loadedDigest: String?
  let recordedDigest: String?
  let footnote: String?
  var showsUnavailableNote = true

  @Environment(\.localization) private var l10n

  var body: some View {
    if loadedDigest != nil || recordedDigest != nil {
      VStack(alignment: .leading, spacing: Theme.Space.note) {
        if let loaded = loadedDigest {
          digestRow(label: digestLabel, digest: loaded)
        }
        if let recorded = recordedDigest, recorded != loadedDigest {
          digestRow(
            label: l10n.string(.settingsHarnessSharedRecordedDigestLabel), digest: recorded)
          if loadedDigest == nil && showsUnavailableNote {
            Text(l10n.string(.settingsHarnessCatDigestUnavail))
              .font(Font.theme.meta)
              .foregroundStyle(Color.theme.textMuted)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        if let footnote {
          Text(footnote)
            .font(Font.theme.meta)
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
  }

  private func digestRow(label: String, digest: String) -> some View {
    VStack(alignment: .leading, spacing: Theme.Space.hair) {
      Text(label)
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)
      Text(digest)
        .font(Font.theme.codeSmall)
        .foregroundStyle(Color.theme.textPrimary)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

/// カタログ診断カード（`.error` 赤 / `.warning` 琥珀・行番号 `L<line>`・無害化メッセージ）。
struct HarnessCatalogDiagnosticsCard: View {
  let diagnostics: [HarnessCatalogDiagnostic]
  @Environment(\.localization) private var l10n

  var body: some View {
    if !diagnostics.isEmpty {
      VStack(alignment: .leading, spacing: Theme.Space.note) {
        Text(l10n.string(.settingsHarnessCatDiagTitle))
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
        ForEach(Array(diagnostics.enumerated()), id: \.offset) { _, diag in
          diagnosticRow(diag)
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

  private func diagnosticRow(_ diag: HarnessCatalogDiagnostic) -> some View {
    let isError = diag.severity == .error
    let message = HarnessTextSanitizer.sanitizeTitle(diag.message, limit: 300)
    return HStack(alignment: .top, spacing: Theme.Space.step) {
      MarkGlyph(
        kind: isError ? .errorCircle : .warning, width: 11,
        color: isError ? Color.theme.danger : Color.theme.stateWaiting
      )
      .padding(.top, 2)
      if let line = diag.line {
        Text("L\(line)")
          .font(Font.theme.codeSmall)
          .foregroundStyle(Color.theme.textMuted)
          .fixedSize()
      }
      Text(message)
        .font(Font.theme.bodySmall)
        .foregroundStyle(isError ? Color.theme.danger : Color.theme.textPrimary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

/// 不可視文字可視化・切り詰め警告・復号本文全文コピーを備えた未信頼本文プレビュー部品。
struct HarnessUntrustedBodyPreview: View {
  let rawBody: String
  let bodyPreview: HarnessSettingsContext.UntrustedDisplayPreview
  let resetKey: String
  let onCopyRawBody: (String) -> Void

  @Environment(\.localization) private var l10n
  @State private var copied = false

  var body: some View {
    let isEmpty = HarnessInstructionText.trimUnicodeWhitespace(rawBody).isEmpty
    VStack(alignment: .leading, spacing: Theme.Space.step) {
      headerRow
      if bodyPreview.containsHiddenCharacters {
        HarnessSettingsBanner(
          style: .warning, message: l10n.string(.settingsHarnessCatHiddenWarn))
      }
      if bodyPreview.truncated {
        HarnessSettingsBanner(
          style: .warning, message: l10n.string(.settingsHarnessCatTruncatedWarn))
      }
      VStack(alignment: .leading, spacing: Theme.Space.note) {
        if isEmpty && !bodyPreview.containsHiddenCharacters {
          Text(l10n.string(.settingsHarnessCatEmptyBody))
            .font(Font.theme.bodySmall)
            .foregroundStyle(Color.theme.textMuted)
            .fixedSize(horizontal: false, vertical: true)
        } else {
          Text(bodyPreview.text)
            .font(Font.theme.codeSmall)
            .foregroundStyle(Color.theme.textSecondary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      .padding(.vertical, Theme.Space.beat)
      .padding(.horizontal, Theme.Space.beat)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(RoundedRectangle(cornerRadius: Theme.Radius.md).fill(Color.theme.bgSunken))
      .overlay(
        RoundedRectangle(cornerRadius: Theme.Radius.md)
          .strokeBorder(Color.theme.surface1, lineWidth: Theme.Stroke.hairline))
    }
    .onChange(of: resetKey) { copied = false }
  }

  private var headerRow: some View {
    HStack(spacing: Theme.Space.step) {
      Text(l10n.string(.settingsHarnessCatPreviewTitle))
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)
      Spacer(minLength: 0)
      Button {
        onCopyRawBody(rawBody)
        copied = true
      } label: {
        HStack(spacing: Theme.Space.tick) {
          if copied {
            MarkGlyph(kind: .success, width: 9, color: Color.theme.success)
          }
          Text(
            l10n.string(
              copied ? .settingsHarnessSharedCopiedRaw : .settingsHarnessSharedCopyRaw))
        }
        .font(Font.theme.codeSmall)
        .foregroundStyle(copied ? Color.theme.success : Color.theme.accentPrimary)
      }
      .buttonStyle(.plain)
      .fixedSize()
    }
  }
}

/// ファイル不在の信頼記録を確認・取消するための共通詳細ビュー（スキル・役割共用）。
struct HarnessAbsentTrustDetailView: View {
  let displayName: String
  let note: String
  let recordedDigest: String
  let errorMessage: String?
  let onRevoke: () -> Void

  @Environment(\.localization) private var l10n

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Space.beat) {
      if let errorMessage {
        HarnessSettingsBanner(style: .danger, message: errorMessage)
      }
      HStack(spacing: Theme.Space.step) {
        Text(displayName)
          .font(Font.theme.labelStrong)
          .foregroundStyle(Color.theme.textPrimary)
          .lineLimit(1)
          .truncationMode(.tail)
        HarnessCatalogLayerPill(source: .repository)
        HarnessCatalogBadgeView(badge: .absentTrust)
        Spacer(minLength: 0)
      }
      Text(note)
        .font(Font.theme.bodySmall)
        .foregroundStyle(Color.theme.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
      HarnessCatalogDigestCard(
        digestLabel: "",
        loadedDigest: nil,
        recordedDigest: recordedDigest,
        footnote: nil,
        showsUnavailableNote: false)
      HStack(spacing: Theme.Space.step) {
        Button(l10n.string(.settingsHarnessSharedActionRevoke), action: onRevoke)
          .buttonStyle(DSSecondaryButtonStyle())
        Spacer(minLength: 0)
      }
    }
    .padding(.horizontal, Theme.Space.bar)
    .padding(.top, Theme.Space.beat)
    .padding(.bottom, Theme.Space.bar)
  }
}
