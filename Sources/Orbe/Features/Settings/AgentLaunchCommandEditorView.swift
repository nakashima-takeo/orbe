import SwiftUI

/// 設定パレット「エージェントの起動コマンド」編集画面（案 2）の本文ビュー。
/// 上部のセグメントバーと低窓スクロール器は `PaletteCard` が所有し、ここは編集フォーム本体のみを描く。
struct AgentLaunchCommandEditorView: View {
  @Bindable var editor: AgentLaunchCommandEditorModel
  let palette: PaletteModel
  @Environment(\.localization) private var l10n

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

  // MARK: - 見出し行

  private var headingRow: some View {
    HStack(spacing: Theme.Space.step) {
      Text(l10n.format(.settingsAgentCmdHeading, editor.activeAgent))
        .font(Font.theme.codeSmall)
        .foregroundStyle(Color.theme.textSecondary)

      statusBadge

      Spacer(minLength: 0)

      Button(
        l10n.string(
          editor.scope == .global
            ? .settingsAgentCmdResetDefault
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
    if editor.isDirty(for: editor.activeAgent) {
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

  private func feedbackText(_ feedback: AgentLaunchCommandEditorModel.Feedback) -> String {
    switch feedback {
    case .saved: l10n.string(.settingsAgentCmdBadgeSaved)
    case .resetToDefault: l10n.string(.settingsAgentCmdBadgeResetDefault)
    case .resetToInherited: l10n.string(.settingsAgentCmdBadgeResetInherited)
    }
  }

  // MARK: - 入力ボックス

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
          editor.scope == .global
            ? .settingsAgentCmdPlaceholderGlobal
            : .settingsAgentCmdPlaceholderWs),
        focusToken: palette.focusToken,
        activeTabKey: editor.activeAgent,
        syncRevision: editor.syncRevision,
        onFocusChange: { editor.isFieldFocused = $0 },
        onCommit: { editor.confirm() },
        onTab: {
          editor.cycleTab(forward: true)
          return true
        },
        onBacktab: {
          editor.cycleTab(forward: false)
          return true
        },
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

  // MARK: - 診断バナー（エラー優先・複数警告は縦並び）

  @ViewBuilder private var diagnosticBanner: some View {
    if let error = editor.displayedError {
      HStack(alignment: .top, spacing: Theme.Space.step) {
        MarkGlyph(kind: .errorCircle, width: 13, color: Color.theme.danger)
          .padding(.top, 1)
        Text(editor.errorMessage(error, l10n: l10n))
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
    } else if !editor.displayedWarnings.isEmpty {
      VStack(alignment: .leading, spacing: Theme.Space.note) {
        ForEach(Array(editor.displayedWarnings.enumerated()), id: \.offset) { _, warning in
          HStack(alignment: .top, spacing: Theme.Space.step) {
            MarkGlyph(kind: .warning, width: 13, color: Color.theme.stateWaiting)
              .padding(.top, 1)
            Text(editor.warningMessage(warning, l10n: l10n))
              .font(Font.theme.bodySmall)
              .lineSpacing(3)
              .foregroundStyle(Color.theme.textPrimary)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
      }
      .padding(.vertical, Theme.Space.step)
      .padding(.horizontal, Theme.Space.beat)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(RoundedRectangle(cornerRadius: Theme.Radius.md).fill(Color.theme.tintWaiting))
      .overlay(
        RoundedRectangle(cornerRadius: Theme.Radius.md)
          .strokeBorder(Color.theme.stateWaiting.opacity(0.30), lineWidth: Theme.Stroke.hairline))
    }
  }

  // MARK: - 実行プレビューカード

  private var previewCard: some View {
    let hasError = editor.displayedError != nil
    return VStack(alignment: .leading, spacing: Theme.Space.step) {
      HStack {
        Text(l10n.string(.settingsAgentCmdPreviewTitle))
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
        Spacer(minLength: 0)
        if hasError {
          Text(l10n.string(.settingsAgentCmdPreviewSyntaxError))
            .font(Font.theme.meta)
            .foregroundStyle(Color.theme.danger)
        }
      }

      VStack(alignment: .leading, spacing: Theme.Space.note) {
        Grid(
          alignment: .leadingFirstTextBaseline,
          horizontalSpacing: Theme.Space.beat, verticalSpacing: Theme.Space.note
        ) {
          GridRow {
            Text(l10n.string(.settingsAgentCmdPreviewNew))
              .font(Font.theme.meta)
              .foregroundStyle(Color.theme.textMuted)
            Text(editor.previewCommand)
              .font(Font.theme.codeSmall)
              .foregroundStyle(Color.theme.textSecondary)
              .fixedSize(horizontal: false, vertical: true)
              .frame(maxWidth: .infinity, alignment: .leading)
          }

          GridRow {
            Text(l10n.string(.settingsAgentCmdPreviewResume))
              .font(Font.theme.meta)
              .foregroundStyle(Color.theme.textMuted)
            ViewThatFits(in: .horizontal) {
              HStack(alignment: .firstTextBaseline, spacing: Theme.Space.note) {
                Text(editor.previewCommand)
                  .font(Font.theme.codeSmall)
                  .foregroundStyle(Color.theme.textSecondary)
                  .lineLimit(1)
                resumeChip
              }
              VStack(alignment: .leading, spacing: Theme.Space.tick) {
                Text(editor.previewCommand)
                  .font(Font.theme.codeSmall)
                  .foregroundStyle(Color.theme.textSecondary)
                  .fixedSize(horizontal: false, vertical: true)
                resumeChip
              }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
          }
        }

        Rectangle()
          .fill(Color.theme.surface1)
          .frame(height: Theme.Stroke.hairline)
          .padding(.vertical, Theme.Space.hair)

        VStack(alignment: .leading, spacing: Theme.Space.hair) {
          if editor.scope == .workspace, let globalCustom = editor.globalCustomCommand {
            Text(l10n.format(.settingsAgentCmdPreviewGlobal, globalCustom))
              .font(Font.theme.meta)
              .foregroundStyle(Color.theme.textMuted)
              .fixedSize(horizontal: false, vertical: true)
          }
          Text(l10n.format(.settingsAgentCmdPreviewFooter, editor.defaultCommand))
            .font(Font.theme.meta)
            .foregroundStyle(Color.theme.textMuted)
            .fixedSize(horizontal: false, vertical: true)
        }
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

  private var resumeChip: some View {
    Text(editor.resumeArgsHint)
      .font(Font.theme.codeSmall)
      .foregroundStyle(Color.theme.accentBright)
      .padding(.horizontal, Theme.Space.note)
      .padding(.vertical, 1)
      .background(RoundedRectangle(cornerRadius: Theme.Radius.sm).fill(Color.theme.tintAccent))
      .fixedSize()
  }
}
