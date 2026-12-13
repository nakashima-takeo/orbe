import SwiftUI

/// チーム共有ルール詳細確認面の表示データ。
struct HarnessSharedRuleDetailModel {
  let entry: HarnessSharedInstructionEntry
  let trustedDigest: String?
  let errorMessage: String?

  var loadedDigest: String? { entry.digestSHA256 }
  var canTrust: Bool { entry.canTrust }
  var canRevoke: Bool { trustedDigest != nil }
}

/// チーム共有ルール（`CLAUDE.md` / `AGENTS.md`）の SHA-256 確認・本文プレビュー・信頼操作画面。
struct HarnessSharedRuleDetailView: View {
  let model: HarnessSharedRuleDetailModel
  let onTrust: () -> Void
  let onRevoke: () -> Void
  @Environment(\.localization) private var l10n

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Space.beat) {
      if let errorMessage = model.errorMessage {
        dangerBanner(errorMessage)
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
    switch model.entry.status {
    case .loaded(_, _, .trusted, _):
      BadgeSpec(
        key: .settingsHarnessSharedBadgeTrusted, foreground: Color.theme.success,
        background: Color.theme.tintSuccess)
    case .loaded(_, _, .untrusted, .digestChanged):
      BadgeSpec(
        key: .settingsHarnessSharedBadgeChanged, foreground: Color.theme.stateWaiting,
        background: Color.theme.tintWaiting)
    case .loaded(_, _, .untrusted, _):
      BadgeSpec(
        key: .settingsHarnessSharedBadgeUntrusted, foreground: Color.theme.stateWaiting,
        background: Color.theme.tintWaiting)
    case .invalid:
      BadgeSpec(
        key: .settingsHarnessSharedBadgeInvalid, foreground: Color.theme.danger,
        background: Color.theme.tintRed)
    case .absent:
      BadgeSpec(
        key: .settingsHarnessSharedBadgeAbsent, foreground: Color.theme.textMuted,
        background: Color.theme.plainPillFill)
    case .skippedCliNative:
      BadgeSpec(
        key: .settingsHarnessSharedBadgeCliNative, foreground: Color.theme.textMuted,
        background: Color.theme.plainPillFill)
    case .repositoryUnresolved:
      BadgeSpec(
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
    if case .invalid(let diagnostic) = model.entry.status {
      dangerBanner(diagnostic.message)
    }
  }

  @ViewBuilder private var contentPreviewSection: some View {
    if case .loaded(let content, _, _, _) = model.entry.status {
      VStack(alignment: .leading, spacing: Theme.Space.note) {
        if HarnessInstructionText.trimUnicodeWhitespace(content).isEmpty {
          Text(l10n.string(.settingsHarnessSharedEmptyContentNote))
            .font(Font.theme.bodySmall)
            .foregroundStyle(Color.theme.textMuted)
            .fixedSize(horizontal: false, vertical: true)
        } else {
          let display = HarnessSettingsContext.truncateForDisplay(content)
          Text(display.text)
            .font(Font.theme.codeSmall)
            .foregroundStyle(Color.theme.textSecondary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
          if display.truncated {
            Text(l10n.string(.settingsHarnessSharedTruncatedNote))
              .font(Font.theme.meta)
              .foregroundStyle(Color.theme.textMuted)
          }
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
  }

  private var actionRow: some View {
    HStack(spacing: Theme.Space.step) {
      if model.canTrust {
        Button(action: onTrust) {
          Text(l10n.string(.settingsHarnessSharedActionTrust))
            .font(Font.theme.caption)
            .foregroundStyle(Color.theme.onAccent)
            .padding(.horizontal, Theme.Space.beat)
            .padding(.vertical, Theme.Space.note)
            .background(
              RoundedRectangle(cornerRadius: Theme.Radius.md).fill(Color.theme.accentPrimary))
        }
        .buttonStyle(.plain)
      }
      if model.canRevoke {
        Button(action: onRevoke) {
          Text(l10n.string(.settingsHarnessSharedActionRevoke))
            .font(Font.theme.caption)
            .foregroundStyle(Color.theme.accentPrimary)
            .padding(.horizontal, Theme.Space.beat)
            .padding(.vertical, Theme.Space.note)
            .background(
              RoundedRectangle(cornerRadius: Theme.Radius.md)
                .strokeBorder(Color.theme.surface1, lineWidth: Theme.Stroke.hairline))
        }
        .buttonStyle(.plain)
      }
      Spacer(minLength: 0)
    }
  }

  private func dangerBanner(_ message: String) -> some View {
    HStack(alignment: .top, spacing: Theme.Space.step) {
      MarkGlyph(kind: .errorCircle, width: 13, color: Color.theme.danger)
        .padding(.top, 1)
      Text(message)
        .font(Font.theme.bodySmall)
        .lineSpacing(3)
        .foregroundStyle(Color.theme.danger)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.vertical, Theme.Space.step)
    .padding(.horizontal, Theme.Space.beat)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: Theme.Radius.md).fill(Color.theme.tintRed))
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Radius.md)
        .strokeBorder(Color.theme.danger.opacity(0.28), lineWidth: Theme.Stroke.hairline))
  }
}
