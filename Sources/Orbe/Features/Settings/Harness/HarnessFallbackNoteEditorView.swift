import SwiftUI

struct HarnessFallbackNoteEditorView: View {
  @Bindable var model: HarnessFallbackNoteEditorModel
  @Environment(\.localization) private var l10n
  @Environment(\.paletteFocusToken) private var focusToken

  private static let lineHeight: CGFloat = 20
  private static let metrics = MessageTextView.Metrics(
    font: Theme.Typography.body, height: lineHeight, lineHeight: lineHeight, leading: 0,
    trailing: 0)

  var body: some View {
    let error = model.errorMessage(l10n)
    VStack(alignment: .leading, spacing: Theme.Space.beat) {
      headingRow
      inputBox(hasError: error != nil)
      if let error {
        HarnessSettingsBanner(style: .danger, message: error)
      }
      Text(l10n.string(.settingsHarnessFallbackNoteFooter))
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.horizontal, Theme.Space.bar)
    .padding(.top, Theme.Space.beat)
    .padding(.bottom, Theme.Space.bar)
  }

  private var headingRow: some View {
    let limit = HarnessFallbackCandidate.maxNoteScalars
    return HStack(spacing: Theme.Space.step) {
      Text(l10n.string(.settingsHarnessFallbackNoteLabel))
        .font(Font.theme.label)
        .foregroundStyle(Color.theme.textSecondary)
      Spacer(minLength: 0)
      Text(verbatim: "\(model.trimmedCount) / \(limit)")
        .font(Font.theme.codeSmall)
        .foregroundStyle(
          model.trimmedCount > limit ? Color.theme.danger : Color.theme.textMuted)
    }
  }

  private func inputBox(hasError: Bool) -> some View {
    OverlayTextEditor(
      text: $model.draft,
      placeholder: l10n.string(.settingsHarnessFallbackNotePlaceholder),
      accessibilityLabel: l10n.string(.settingsHarnessFallbackNoteLabel),
      metrics: Self.metrics,
      minHeight: Self.lineHeight,
      maxLines: 3,
      placeholderColor: Theme.Color.textMuted,
      focusToken: focusToken,
      allowsNewlines: false,
      onCommit: { model.onCommit() },
      onFocusChange: { model.isFieldFocused = $0 },
      onEscape: { model.onEscape() }
    )
    .padding(.horizontal, Theme.Space.beat)
    .padding(.vertical, Theme.Space.step)
    .background(RoundedRectangle(cornerRadius: Theme.Radius.md).fill(Color.theme.inputWash))
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Radius.md)
        .strokeBorder(
          borderColor(hasError: hasError),
          lineWidth: hasError || model.isFieldFocused ? 1.25 : Theme.Stroke.hairline))
  }

  private func borderColor(hasError: Bool) -> Color {
    if hasError { return Color.theme.danger }
    if model.isFieldFocused { return Color.theme.accentPrimary.opacity(0.65) }
    return Color.theme.inputBorder
  }
}
