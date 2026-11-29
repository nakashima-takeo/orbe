import SwiftUI

/// 設定パレット「エージェントの起動コマンド」編集画面（案 2）の本文ビュー。
/// 上部に共有 `PaletteSegmentBar` を固定し、下のフォーム本体を低窓時のみスクロール可能にする。
struct AgentLaunchCommandEditorView: View {
  @Bindable var editor: AgentLaunchCommandEditorModel
  let palette: PaletteModel
  @Environment(\.localization) private var l10n
  @Environment(\.paletteCustomBodyMaxHeight) private var maxBodyHeight
  @State private var segmentBarHeight: CGFloat = 0

  private var scrollMaxHeight: CGFloat {
    guard let maxBodyHeight else { return .infinity }
    return max(0, maxBodyHeight - segmentBarHeight)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      segmentBar
        .background(
          GeometryReader { proxy in
            Color.clear.preference(key: SegmentBarHeightKey.self, value: proxy.size.height)
          })

      if scrollMaxHeight > 0 {
        ScrollView {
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
        .frame(maxHeight: scrollMaxHeight)
        .fixedSize(horizontal: false, vertical: true)
        .scrollIndicators(.automatic)
      }
    }
    .onPreferenceChange(SegmentBarHeightKey.self) { segmentBarHeight = $0 }
  }

  // MARK: - セグメントタブ

  private var segmentBar: some View {
    PaletteSegmentBar(
      items: editor.tabs,
      isActive: { $0.command == editor.activeAgent },
      onSelect: { _, tab in editor.selectTab(tab.command) },
      label: { tab, _ in
        HStack(spacing: Theme.Space.note) {
          Text(tab.command)
          tabIndicatorView(editor.indicator(for: tab.command))
        }
      }
    )
    .padding(.horizontal, Theme.Space.bar)
    .padding(.top, Theme.Space.beat)
    .padding(.bottom, Theme.Space.step)
  }

  @ViewBuilder
  private func tabIndicatorView(_ indicator: AgentLaunchCommandEditorModel.TabIndicator)
    -> some View
  {
    switch indicator {
    case .none:
      EmptyView()
    case .saved:
      Circle()
        .fill(Color.theme.accentPrimary)
        .frame(width: 5, height: 5)
    case .dirty:
      Circle()
        .strokeBorder(Color.theme.stateWaiting, lineWidth: 1.3)
        .frame(width: 5, height: 5)
    }
  }

  // MARK: - 見出し行

  private var headingRow: some View {
    HStack(spacing: Theme.Space.step) {
      Text(l10n.format(.settingsAgentCmdHeading, editor.activeAgent))
        .font(Font.theme.body)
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
      .font(Font.theme.meta)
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
    if editor.isFieldFocused { return Color.theme.accentPrimary.opacity(0.5) }
    return Color.theme.inputBorder
  }

  private var commandInputBox: some View {
    HStack(alignment: .top, spacing: Theme.Space.step) {
      Text("❯")
        .font(Font.theme.code)
        .foregroundStyle(Color.theme.accentPrimary)
        .padding(.top, 2)

      CommandTextField(
        text: $editor.currentDraft,
        placeholder: l10n.string(
          editor.scope == .global
            ? .settingsAgentCmdPlaceholderGlobal
            : .settingsAgentCmdPlaceholderWs),
        focusToken: palette.focusToken,
        activeTabKey: editor.activeAgent,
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
    .padding(.vertical, Theme.Space.step + Theme.Space.hair)
    .background(RoundedRectangle(cornerRadius: Theme.Radius.md).fill(Color.theme.inputWash))
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Radius.md)
        .strokeBorder(inputBorderColor, lineWidth: Theme.Stroke.hairline))
  }

  // MARK: - 診断バナー（エラー優先・複数警告は縦並び）

  @ViewBuilder private var diagnosticBanner: some View {
    if let error = editor.displayedError {
      HStack(alignment: .top, spacing: Theme.Space.step) {
        MarkGlyph(kind: .errorCircle, width: 14, color: Color.theme.danger)
          .padding(.top, 2)
        Text(editor.errorMessage(error, l10n: l10n))
          .font(Font.theme.body)
          .foregroundStyle(Color.theme.danger)
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(.vertical, Theme.Space.step + Theme.Space.hair)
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
            MarkGlyph(kind: .warning, width: 14, color: Color.theme.stateWaiting)
              .padding(.top, 2)
            Text(editor.warningMessage(warning, l10n: l10n))
              .font(Font.theme.body)
              .foregroundStyle(Color.theme.textPrimary)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
      }
      .padding(.vertical, Theme.Space.step + Theme.Space.hair)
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
        previewRow(label: l10n.string(.settingsAgentCmdPreviewNew)) {
          Text(editor.previewCommand)
            .font(Font.theme.codeSmall)
            .foregroundStyle(Color.theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
        }

        previewRow(label: l10n.string(.settingsAgentCmdPreviewResume)) {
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

  private func previewRow<Content: View>(label: String, @ViewBuilder content: () -> Content)
    -> some View
  {
    HStack(alignment: .firstTextBaseline, spacing: Theme.Space.beat) {
      Text(label)
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)
        .frame(width: 36, alignment: .leading)
      content()
        .frame(maxWidth: .infinity, alignment: .leading)
    }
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

private struct SegmentBarHeightKey: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}
