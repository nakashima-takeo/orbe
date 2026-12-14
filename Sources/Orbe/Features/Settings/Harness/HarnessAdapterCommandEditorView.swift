import SwiftUI

/// ACP アダプタのカスタムコマンド編集画面の本文ビュー（`CommandTextField`・`HarnessSettingsBanner` 共有）。
struct HarnessAdapterCommandEditorView: View {
  @Bindable var editor: HarnessAdapterCommandEditorModel
  @Environment(\.localization) private var l10n
  @Environment(\.paletteFocusToken) private var focusToken

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Space.beat) {
      headingRow
      commandInputBox
      diagnosticBanner
      previewCard
    }
    .padding(.horizontal, Theme.Space.bar)
    .padding(.top, Theme.Space.tick)
    .padding(.bottom, Theme.Space.bar)
  }

  private var headingRow: some View {
    HStack(spacing: Theme.Space.step) {
      Text(l10n.format(.harnessAdapterCmdHeading, editor.kind.rawValue))
        .font(Font.theme.codeSmall)
        .foregroundStyle(Color.theme.textSecondary)

      statusBadge

      Spacer(minLength: 0)

      Button(
        l10n.string(
          editor.activeScope == .global
            ? .harnessAdapterCmdResetGlobal
            : .settingsAgentCmdResetInherited)
      ) {
        editor.reset()
      }
      .buttonStyle(.plain)
      .font(Font.theme.codeSmall)
      .foregroundStyle(Color.theme.accentPrimary)
      .opacity(editor.canReset ? 1 : Theme.Opacity.disabled)
      .disabled(!editor.canReset)
    }
  }

  @ViewBuilder private var statusBadge: some View {
    if editor.isDirty(for: editor.activeScope) {
      Text(l10n.string(.settingsAgentCmdBadgeUnsaved))
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.stateWaiting)
        .padding(.horizontal, Theme.Space.note)
        .padding(.vertical, Theme.Space.hair)
        .background(
          RoundedRectangle(cornerRadius: Theme.Radius.sm).fill(Color.theme.tintWaiting))
    } else if let feedback = editor.feedback {
      HStack(spacing: Theme.Space.tick) {
        MarkGlyph(kind: .success, width: 9, color: Color.theme.success)
        Text(feedbackText(feedback))
      }
      .font(Font.theme.meta)
      .foregroundStyle(Color.theme.success)
      .padding(.horizontal, Theme.Space.note)
      .padding(.vertical, Theme.Space.hair)
      .background(
        RoundedRectangle(cornerRadius: Theme.Radius.sm).fill(Color.theme.tintSuccess))
    }
  }

  private func feedbackText(_ feedback: HarnessAdapterCommandEditorModel.Feedback) -> String {
    switch feedback {
    case .saved: l10n.string(.settingsAgentCmdBadgeSaved)
    case .clearedGlobal: l10n.string(.harnessAdapterCmdBadgeCleared)
    case .resetToInherited: l10n.string(.settingsAgentCmdBadgeResetInherited)
    }
  }

  private var inputBorderColor: Color {
    if editor.displayedError != nil { return Color.theme.danger }
    if editor.isFieldFocused { return Color.theme.accentPrimary.opacity(0.65) }
    return Color.theme.inputBorder
  }

  private var inputBorderWidth: CGFloat {
    if editor.displayedError != nil || editor.isFieldFocused { return 1.25 }
    return Theme.Stroke.hairline
  }

  private var commandInputBox: some View {
    HStack(alignment: .top, spacing: Theme.Space.step) {
      Text("❯")
        .font(Font.theme.code)
        .foregroundStyle(Color.theme.accentPrimary)
        .frame(height: CommandTextField.metrics.height)

      CommandTextField(
        text: $editor.currentDraft,
        placeholder: l10n.string(
          editor.activeScope == .global
            ? .harnessAdapterCmdPlaceholderGl
            : .settingsAgentCmdPlaceholderWs),
        focusToken: focusToken,
        activeTabKey:
          "\(editor.kind.rawValue):\(editor.activeScope == .global ? "global" : "workspace")",
        syncRevision: editor.syncRevision,
        onFocusChange: { editor.isFieldFocused = $0 },
        onCommit: { editor.confirm() },
        onEscape: { editor.onDismiss() }
      )
    }
    .padding(.horizontal, Theme.Space.beat)
    .padding(.vertical, Theme.Space.step)
    .background(RoundedRectangle(cornerRadius: Theme.Radius.md).fill(Color.theme.inputWash))
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Radius.md)
        .strokeBorder(inputBorderColor, lineWidth: inputBorderWidth))
  }

  @ViewBuilder private var diagnosticBanner: some View {
    if let error = editor.displayedError {
      HarnessSettingsBanner(style: .danger, message: editor.errorMessage(error, l10n: l10n))
    } else if !editor.displayedWarnings.isEmpty {
      VStack(alignment: .leading, spacing: Theme.Space.note) {
        ForEach(Array(editor.displayedWarnings.enumerated()), id: \.offset) { _, warning in
          let text = editor.warningMessage(warning, l10n: l10n)
          if !text.isEmpty {
            HarnessSettingsBanner(style: .warning, message: text)
          }
        }
      }
    }
  }

  private var previewCard: some View {
    let hasError = editor.displayedError != nil
    let execPreview = editor.previewCustomCommand.map {
      HarnessAdapterPresentation.formatCommandForPreview($0)
    }
    let globalPreview =
      editor.activeScope == .workspace
      ? editor.globalSaved.map { HarnessAdapterPresentation.formatCommandForPreview($0) }
      : nil
    let hasHiddenChars =
      (execPreview?.containsHiddenCharacters ?? false)
      || (globalPreview?.containsHiddenCharacters ?? false)
    let isTruncated =
      (execPreview?.truncated ?? false)
      || (globalPreview?.truncated ?? false)

    return VStack(alignment: .leading, spacing: Theme.Space.step) {
      HStack {
        Text(l10n.string(.harnessAdapterCmdPreviewTitle))
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
        Spacer(minLength: 0)
        if hasError {
          Text(l10n.string(.settingsAgentCmdPreviewSyntaxError))
            .font(Font.theme.meta)
            .foregroundStyle(Color.theme.danger)
        }
      }

      if hasHiddenChars {
        HarnessSettingsBanner(
          style: .warning, message: l10n.string(.harnessAdapterCmdPreviewHiddenWarn))
      }

      if isTruncated {
        HarnessSettingsBanner(
          style: .warning, message: l10n.string(.harnessAdapterCmdPreviewTruncWarn))
      }

      VStack(alignment: .leading, spacing: Theme.Space.note) {
        previewContent(execPreview: execPreview)

        Rectangle()
          .fill(Color.theme.surface1)
          .frame(height: Theme.Stroke.hairline)
          .padding(.vertical, Theme.Space.hair)

        previewFooter(globalPreview: globalPreview)
      }
      .opacity(hasError ? Theme.Opacity.disabled : 1)
    }
    .padding(.vertical, Theme.Space.beat)
    .padding(.horizontal, Theme.Space.beat + Theme.Space.hair)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: Theme.Radius.md).fill(Color.theme.bgSunken))
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Radius.md)
        .strokeBorder(Color.theme.surface1, lineWidth: Theme.Stroke.hairline))
  }

  private func previewContent(
    execPreview: HarnessSettingsContext.UntrustedDisplayPreview?
  ) -> some View {
    let labelKey: L10nKey =
      execPreview != nil ? .harnessAdapterCmdPreviewExec : .harnessAdapterCmdPreviewFallback
    let value = execPreview?.text ?? editor.fallbackSummary(l10n)
    return Grid(
      alignment: .leadingFirstTextBaseline,
      horizontalSpacing: Theme.Space.beat, verticalSpacing: Theme.Space.note
    ) {
      GridRow {
        Text(l10n.string(labelKey))
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
        Text(value)
          .font(Font.theme.codeSmall)
          .foregroundStyle(Color.theme.textSecondary)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }

  private func previewFooter(
    globalPreview: HarnessSettingsContext.UntrustedDisplayPreview?
  ) -> some View {
    VStack(alignment: .leading, spacing: Theme.Space.hair) {
      if let globalPreview {
        Text(l10n.format(.settingsAgentCmdPreviewGlobal, globalPreview.text))
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
          .fixedSize(horizontal: false, vertical: true)
      }
      Text(l10n.format(.harnessAdapterCmdPreviewFooter, editor.kind.defaultAdapterCommand))
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)
        .fixedSize(horizontal: false, vertical: true)
      if editor.kind == .codex {
        Text(l10n.string(.harnessAdapterCmdPreviewCodexEnv))
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}
