import SwiftUI

/// チーム共有ルール詳細確認面の表示データ。
struct HarnessSharedRuleDetailModel {
  let entry: HarnessSharedInstructionEntry
  let trustedDigest: String?
  let isConfigAvailable: Bool
  let errorMessage: String?
  let contentPreview: HarnessSettingsContext.UntrustedDisplayPreview?

  init(
    entry: HarnessSharedInstructionEntry,
    trustedDigest: String?,
    isConfigAvailable: Bool = true,
    errorMessage: String?
  ) {
    self.entry = entry
    self.trustedDigest = isConfigAvailable ? trustedDigest : nil
    self.isConfigAvailable = isConfigAvailable
    self.errorMessage = errorMessage
    self.contentPreview =
      isConfigAvailable
      ? entry.content.map { HarnessSettingsContext.formatForUntrustedDisplay($0) }
      : nil
  }

  var loadedDigest: String? { isConfigAvailable ? entry.digestSHA256 : nil }
  var canTrust: Bool { isConfigAvailable && entry.canTrust }
  var canRevoke: Bool { isConfigAvailable && trustedDigest != nil }
}

/// チーム共有ルール（`CLAUDE.md` / `AGENTS.md`）の SHA-256 確認・本文プレビュー・信頼操作画面。
struct HarnessSharedRuleDetailView: View {
  let model: HarnessSharedRuleDetailModel
  let onTrust: () -> Void
  let onRevoke: () -> Void
  let onCopyRawContent: (String) -> Void
  @Environment(\.localization) private var l10n
  @State private var copiedRawContent = false

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Space.beat) {
      if !model.isConfigAvailable {
        HarnessSettingsBanner(
          style: .danger, message: l10n.string(.settingsHarnessDbUnavailable))
      }
      if let errorMessage = model.errorMessage {
        HarnessSettingsBanner(style: .danger, message: errorMessage)
      }
      headerSection
      digestSection
      diagnosticSection
      contentPreviewSection
      if model.canTrust || model.canRevoke {
        actionRow
      }
    }
    .padding(.horizontal, Theme.Space.bar)
    .padding(.top, Theme.Space.beat)
    .padding(.bottom, Theme.Space.bar)
    .onChange(of: model.loadedDigest) { copiedRawContent = false }
  }

  private var headerSection: some View {
    VStack(alignment: .leading, spacing: Theme.Space.tick) {
      HStack(spacing: Theme.Space.step) {
        Text(model.entry.file.rawValue)
          .font(Font.theme.labelStrong)
          .foregroundStyle(Color.theme.textPrimary)
        statusBadge
        Spacer(minLength: 0)
      }
      if let path = model.entry.filePath {
        Text(HarnessSettingsContext.abbreviateHomePath(path))
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
          .truncationMode(.middle)
          .textSelection(.enabled)
      }
    }
  }

  private var statusBadge: some View {
    let spec = badgeSpec
    return Text(l10n.string(spec.key))
      .font(Font.theme.meta)
      .foregroundStyle(spec.foreground)
      .padding(.horizontal, Theme.Space.note)
      .padding(.vertical, Theme.Space.hair)
      .background(RoundedRectangle(cornerRadius: Theme.Radius.sm).fill(spec.background))
  }

  private struct BadgeSpec {
    let key: L10nKey
    let foreground: Color
    let background: Color
  }

  private var badgeSpec: BadgeSpec {
    guard model.isConfigAvailable else {
      return BadgeSpec(
        key: .settingsHarnessSharedBadgeDbUnavailable, foreground: Color.theme.danger,
        background: Color.theme.tintRed)
    }
    switch model.entry.status {
    case .loaded(_, _, .trusted, _):
      return BadgeSpec(
        key: .settingsHarnessSharedBadgeTrusted, foreground: Color.theme.success,
        background: Color.theme.tintSuccess)
    case .loaded(_, _, .untrusted, .digestChanged):
      return BadgeSpec(
        key: .settingsHarnessSharedBadgeChanged, foreground: Color.theme.stateWaiting,
        background: Color.theme.tintWaiting)
    case .loaded(_, _, .untrusted, _):
      return BadgeSpec(
        key: .settingsHarnessSharedBadgeUntrusted, foreground: Color.theme.stateWaiting,
        background: Color.theme.tintWaiting)
    case .invalid:
      return BadgeSpec(
        key: .settingsHarnessSharedBadgeInvalid, foreground: Color.theme.danger,
        background: Color.theme.tintRed)
    case .absent:
      return BadgeSpec(
        key: .settingsHarnessSharedBadgeAbsent, foreground: Color.theme.textMuted,
        background: Color.theme.plainPillFill)
    case .skippedCliNative:
      return BadgeSpec(
        key: .settingsHarnessSharedBadgeCliNative, foreground: Color.theme.textMuted,
        background: Color.theme.plainPillFill)
    case .repositoryUnresolved:
      return BadgeSpec(
        key: .settingsHarnessSharedBadgeUnresolved, foreground: Color.theme.textMuted,
        background: Color.theme.plainPillFill)
    }
  }

  @ViewBuilder private var digestSection: some View {
    if model.loadedDigest != nil || model.trustedDigest != nil {
      VStack(alignment: .leading, spacing: Theme.Space.note) {
        if let loaded = model.loadedDigest {
          digestRow(label: l10n.string(.settingsHarnessSharedDigestLabel), digest: loaded)
        }
        if let recorded = model.trustedDigest, recorded != model.loadedDigest {
          digestRow(
            label: l10n.string(.settingsHarnessSharedRecordedDigestLabel), digest: recorded)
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

  @ViewBuilder private var diagnosticSection: some View {
    if model.isConfigAvailable, case .invalid(let diagnostic) = model.entry.status {
      HarnessSettingsBanner(style: .danger, message: diagnostic.message)
    }
  }

  @ViewBuilder private var contentPreviewSection: some View {
    if let content = model.entry.content, let display = model.contentPreview {
      let isEmpty = HarnessInstructionText.trimUnicodeWhitespace(content).isEmpty
      VStack(alignment: .leading, spacing: Theme.Space.step) {
        previewHeaderRow(rawContent: content)
        if display.containsHiddenCharacters {
          HarnessSettingsBanner(
            style: .warning, message: l10n.string(.settingsHarnessSharedHiddenWarn))
        }
        if display.truncated {
          HarnessSettingsBanner(
            style: .warning, message: l10n.string(.settingsHarnessSharedTruncatedWarn))
        }
        previewBodyBox(display: display, isEmpty: isEmpty)
      }
    }
  }

  private func previewHeaderRow(rawContent: String) -> some View {
    HStack(spacing: Theme.Space.step) {
      Text(l10n.string(.settingsHarnessSharedPreviewTitle))
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)
      Spacer(minLength: 0)
      Button {
        onCopyRawContent(rawContent)
        copiedRawContent = true
      } label: {
        HStack(spacing: Theme.Space.tick) {
          if copiedRawContent {
            MarkGlyph(kind: .success, width: 9, color: Color.theme.success)
          }
          Text(
            l10n.string(
              copiedRawContent
                ? .settingsHarnessSharedCopiedRaw
                : .settingsHarnessSharedCopyRaw))
        }
        .font(Font.theme.codeSmall)
        .foregroundStyle(copiedRawContent ? Color.theme.success : Color.theme.accentPrimary)
      }
      .buttonStyle(.plain)
      .fixedSize()
    }
  }

  private func previewBodyBox(
    display: HarnessSettingsContext.UntrustedDisplayPreview, isEmpty: Bool
  ) -> some View {
    VStack(alignment: .leading, spacing: Theme.Space.note) {
      if isEmpty && !display.containsHiddenCharacters {
        Text(l10n.string(.settingsHarnessSharedEmptyContentNote))
          .font(Font.theme.bodySmall)
          .foregroundStyle(Color.theme.textMuted)
          .fixedSize(horizontal: false, vertical: true)
      } else {
        Text(display.text)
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
