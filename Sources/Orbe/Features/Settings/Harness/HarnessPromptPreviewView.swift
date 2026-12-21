import SwiftUI

/// 設定パレット「合成プレビュー」の本文ビュー。
struct HarnessPromptPreviewView: View {
  @Bindable var model: HarnessPromptPreviewModel
  @Environment(\.localization) private var l10n

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Space.beat) {
      topControlRow
      statusBanners
      HarnessPromptPreviewSummaryCard(model: model)
      promptBodyCard
    }
    .padding(.horizontal, Theme.Space.bar)
    .padding(.top, Theme.Space.tick)
    .padding(.bottom, Theme.Space.bar)
  }

  private var topControlRow: some View {
    HStack(spacing: Theme.Space.step) {
      roleSelector
      Spacer(minLength: 0)
      Text(
        l10n.plural(
          model.totalCharacterCount,
          one: .settingsHarnessPreviewCharCountOne,
          other: .settingsHarnessPreviewCharCountOther)
      )
      .font(Font.theme.meta)
      .foregroundStyle(Color.theme.textMuted)
      .fixedSize()
      copyButton
    }
  }

  @ViewBuilder private var roleSelector: some View {
    if model.availableRoles.isEmpty {
      Text(l10n.string(.settingsHarnessPreviewRootRole))
        .font(Font.theme.codeSmall)
        .foregroundStyle(Color.theme.textPrimary)
        .lineLimit(1)
        .truncationMode(.tail)
    } else {
      Menu {
        Button(l10n.string(.settingsHarnessPreviewRootRole)) {
          model.selectTarget(.root)
        }
        ForEach(model.availableRoles, id: \.identity) { role in
          Button(roleLabel(role.identity)) {
            model.selectTarget(.role(role.identity))
          }
        }
      } label: {
        Text(currentTargetLabel)
          .font(Font.theme.codeSmall)
          .foregroundStyle(Color.theme.textPrimary)
          .lineLimit(1)
          .truncationMode(.tail)
      }
      .menuStyle(.button)
      .buttonStyle(.borderless)
      .fixedSize(horizontal: false, vertical: true)
    }
  }

  private var currentTargetLabel: String {
    switch model.selectedTarget {
    case .root: l10n.string(.settingsHarnessPreviewRootRole)
    case .role(let identity): roleLabel(identity)
    }
  }

  private func roleLabel(_ identity: HarnessRoleIdentity) -> String {
    let key: L10nKey =
      identity.source == .repository
      ? .settingsHarnessPreviewRoleRepo
      : .settingsHarnessPreviewRoleUser
    return l10n.format(key, identity.name)
  }

  private var copyButton: some View {
    Button {
      model.copyFullText()
    } label: {
      HStack(spacing: Theme.Space.tick) {
        if model.copiedFeedback {
          MarkGlyph(kind: .success, width: 9, color: Color.theme.success)
        }
        Text(
          l10n.string(
            model.copiedFeedback
              ? .settingsHarnessPreviewCopied
              : .settingsHarnessPreviewCopy))
      }
      .font(Font.theme.codeSmall)
      .foregroundStyle(model.copiedFeedback ? Color.theme.success : Color.theme.accentPrimary)
    }
    .buttonStyle(.plain)
    .fixedSize()
  }

  @ViewBuilder private var statusBanners: some View {
    if !model.isConfigAvailable {
      HarnessSettingsBanner(
        style: .warning, message: l10n.string(.settingsHarnessPreviewDbUnavailable))
    }
  }

  private var promptBodyCard: some View {
    let display = model.displayPreview
    return VStack(alignment: .leading, spacing: Theme.Space.step) {
      if display.containsHiddenCharacters {
        HarnessSettingsBanner(
          style: .warning, message: l10n.string(.settingsHarnessPreviewHiddenWarn))
      }
      VStack(alignment: .leading, spacing: Theme.Space.step) {
        Text(display.text)
          .font(Font.theme.codeSmall)
          .foregroundStyle(Color.theme.textSecondary)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
        if display.truncated {
          Text(l10n.string(.settingsHarnessPreviewTruncatedNote))
            .font(Font.theme.meta)
            .foregroundStyle(Color.theme.textMuted)
            .fixedSize(horizontal: false, vertical: true)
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
}
