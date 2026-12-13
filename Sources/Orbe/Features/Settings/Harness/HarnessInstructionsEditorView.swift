import SwiftUI

/// 設定パレット「ローカル指示」の本文ビュー。
struct HarnessInstructionsEditorView: View {
  @Bindable var model: HarnessInstructionsEditorModel
  @Environment(\.localization) private var l10n
  @Environment(\.paletteFocusToken) private var focusToken

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Space.beat) {
      if !model.isConfigAvailable {
        dangerBanner(l10n.string(.settingsHarnessDbUnavailable))
      } else if !model.canEditActiveLayer {
        nonGitCard
      } else {
        headingRow
        errorBanner
        editorBox
        reflectionNote
      }
    }
    .padding(.horizontal, Theme.Space.bar)
    .padding(.top, Theme.Space.tick)
    .padding(.bottom, Theme.Space.bar)
  }

  private var headingRow: some View {
    HStack(spacing: Theme.Space.step) {
      Text(scopeSubtitle)
        .font(Font.theme.codeSmall)
        .foregroundStyle(Color.theme.textSecondary)
        .lineLimit(1)
        .truncationMode(.tail)

      statusBadge

      Spacer(minLength: 0)

      if model.showsByteCount {
        Text(
          l10n.format(
            .settingsHarnessInstructionsByteUsage,
            HarnessSettingsContext.formatMiBRoundedUp(bytes: model.activeByteCount))
        )
        .font(Font.theme.meta)
        .foregroundStyle(
          model.activeValidationError != nil ? Color.theme.danger : Color.theme.textMuted)
      }

      Button(l10n.string(.settingsHarnessInstructionsClear)) {
        model.clearActiveLayer()
      }
      .buttonStyle(.plain)
      .font(Font.theme.codeSmall)
      .foregroundStyle(Color.theme.accentPrimary)
      .opacity(model.canClear ? 1 : Theme.Opacity.disabled)
      .disabled(!model.canClear)
    }
  }

  private var scopeSubtitle: String {
    switch model.activeLayer {
    case .repository:
      let name = model.context.sanitizedTargetName ?? l10n.string(.settingsHarnessTargetUnresolved)
      return l10n.format(.settingsHarnessInstructionsScopeRepo, name)
    case .workspace:
      return l10n.format(
        .settingsHarnessInstructionsScopeWs, model.context.sanitizedWorkspaceName)
    case .global:
      return l10n.string(.settingsHarnessInstructionsScopeGlobal)
    }
  }

  @ViewBuilder private var statusBadge: some View {
    if model.isDirty(for: model.activeLayer) {
      Text(l10n.string(.settingsHarnessInstructionsBadgeUnsaved))
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.stateWaiting)
        .padding(.horizontal, Theme.Space.note)
        .padding(.vertical, Theme.Space.hair)
        .background(
          RoundedRectangle(cornerRadius: Theme.Radius.sm).fill(Color.theme.tintWaiting))
    } else if let feedback = model.feedback {
      HStack(spacing: Theme.Space.tick) {
        MarkGlyph(kind: .success, width: 9, color: Color.theme.success)
        Text(
          l10n.string(
            feedback == .saved
              ? .settingsHarnessInstructionsBadgeSaved
              : .settingsHarnessInstructionsBadgeDeleted))
      }
      .font(Font.theme.meta)
      .foregroundStyle(Color.theme.success)
      .padding(.horizontal, Theme.Space.note)
      .padding(.vertical, Theme.Space.hair)
      .background(
        RoundedRectangle(cornerRadius: Theme.Radius.sm).fill(Color.theme.tintSuccess))
    }
  }

  private var inputBorderColor: Color {
    if model.activeValidationError != nil || model.saveError != nil { return Color.theme.danger }
    if model.isFieldFocused { return Color.theme.accentPrimary.opacity(0.65) }
    return Color.theme.inputBorder
  }

  private var inputBorderWidth: CGFloat {
    if model.activeValidationError != nil || model.saveError != nil || model.isFieldFocused {
      return 1.25
    }
    return Theme.Stroke.hairline
  }

  private var editorBox: some View {
    InstructionTextEditor(
      text: $model.currentDraft,
      placeholder: l10n.string(.settingsHarnessInstructionsPlaceholder),
      focusToken: focusToken,
      activeTabKey: model.activeLayer.tabKey,
      syncRevision: model.syncRevision,
      onFocusChange: { model.isFieldFocused = $0 },
      onEscape: { model.onEscape() }
    )
    .padding(.horizontal, Theme.Space.beat)
    .padding(.vertical, Theme.Space.step)
    .background(RoundedRectangle(cornerRadius: Theme.Radius.md).fill(Color.theme.inputWash))
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Radius.md)
        .strokeBorder(inputBorderColor, lineWidth: inputBorderWidth))
  }

  @ViewBuilder private var errorBanner: some View {
    if let message = activeErrorMessage {
      dangerBanner(message)
    }
  }

  private var activeErrorMessage: String? {
    if let validation = model.activeValidationError {
      switch validation {
      case .tooLarge(let actualBytes):
        return l10n.format(
          .settingsHarnessInstructionsErrTooLarge,
          HarnessSettingsContext.formatMiBRoundedUp(bytes: actualBytes))
      case .containsNul:
        return l10n.string(.settingsHarnessInstructionsErrNul)
      }
    }
    return model.saveError
  }

  private var nonGitCard: some View {
    VStack(alignment: .leading, spacing: Theme.Space.note) {
      Text(l10n.string(.settingsHarnessInstructionsNonGitTitle))
        .font(Font.theme.label)
        .foregroundStyle(Color.theme.textPrimary)
      Text(l10n.string(.settingsHarnessInstructionsNonGitBody))
        .font(Font.theme.bodySmall)
        .lineSpacing(3)
        .foregroundStyle(Color.theme.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.vertical, Theme.Space.beat)
    .padding(.horizontal, Theme.Space.beat + Theme.Space.hair)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: Theme.Radius.md).fill(Color.theme.bgSunken))
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Radius.md)
        .strokeBorder(Color.theme.surface1, lineWidth: Theme.Stroke.hairline))
  }

  private var reflectionNote: some View {
    Text(l10n.string(.settingsHarnessInstructionsNextNote))
      .font(Font.theme.meta)
      .foregroundStyle(Color.theme.textMuted)
      .fixedSize(horizontal: false, vertical: true)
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
