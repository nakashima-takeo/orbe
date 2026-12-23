import SwiftUI

/// 項目の本文の表示形。無害化して長さを抑えた文と、先頭の `/<名前>`。
struct HarnessStashPreviewText: Equatable {
  let skill: String?
  let body: String

  /// 表示は最大 3 行なので、読む量も抑える。
  private static let maxCharacters = 2048

  init(_ raw: String) {
    let head = String(raw.drop(while: \.isWhitespace).prefix(Self.maxCharacters))
    let text = HarnessTextSanitizer.sanitizeOutputResult(
      head, maxBytes: Self.maxCharacters * 4, maxLines: Theme.Layout.harnessStashCardMaxLines + 1
    ).text.trimmingCharacters(in: .whitespacesAndNewlines)
    let name = text.dropFirst().prefix { !$0.isWhitespace }
    if text.hasPrefix("/"), HarnessIdentifier.isValidSkillName(String(name)) {
      skill = "/\(name)"
      body = text.dropFirst(name.count + 1).trimmingCharacters(in: .whitespacesAndNewlines)
    } else {
      skill = nil
      body = text
    }
  }
}

/// Stash の 1 件のカード。本文は最大 3 行で省き、右端に削除（選択・ホバー中だけ）と送信のボタンを置く。
struct HarnessStashItemCard: View {
  let item: HarnessStashItem
  let isSelected: Bool
  let canSend: Bool
  let sendLabel: String
  let onSend: () -> Void
  let onDelete: () -> Void

  @Environment(\.localization) private var l10n
  @Environment(\.chromeFontResolver) private var fontResolver
  @State private var isHovered = false
  @State private var isSendHovered = false
  @State private var isDeleteHovered = false

  var body: some View {
    let isActive = isSelected || isHovered
    HStack(spacing: Theme.Layout.harnessStashCardGap) {
      preview
        .foregroundStyle(isActive ? Color.theme.textPrimary : Color.theme.textSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: Theme.Layout.harnessStashButtonGap) {
        deleteButton
          .opacity(isActive ? 1 : 0)
          .accessibilityHidden(!isActive)
        sendButton
      }
    }
    .padding(.vertical, Theme.Layout.harnessStashCardPadY)
    .padding(.leading, Theme.Layout.harnessStashCardPadLeading)
    .padding(.trailing, Theme.Layout.harnessStashCardPadTrailing)
    .harnessStashCardSurface(
      fill: isSelected
        ? Color.theme.selectionFill
        : Color.theme.surfaceInk.opacity(
          isHovered ? Theme.Opacity.harnessStashCardHover : Theme.Opacity.harnessStashCard),
      border: isSelected
        ? Color.theme.harnessStashCardBorderSelected
        : (isHovered
          ? Color.theme.harnessStashCardBorderHover : Color.theme.harnessStashCardBorder)
    )
    .contentShape(Rectangle())
    .onHover { isHovered = $0 }
  }

  private var preview: some View {
    let content = HarnessStashPreviewText(item.text)
    let leading = Theme.Typography.harnessStashBody.extraLeading(
      lineHeight: Theme.Typography.harnessStashBodyLineHeight)
    return previewText(content)
      .lineSpacing(leading)
      .lineLimit(Theme.Layout.harnessStashCardMaxLines)
      .truncationMode(.tail)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.vertical, leading / 2)
  }

  private func previewText(_ content: HarnessStashPreviewText) -> Text {
    let body = fontResolver.text(content.body, base: Theme.Typography.harnessStashBody)
      .font(Font.theme.harnessStashBody)
    guard let skill = content.skill else { return body }
    return Text(verbatim: skill)
      .font(Font.theme.harnessStashSkill)
      .foregroundStyle(Color.theme.accentBright)
      + Text(verbatim: " ").font(Font.theme.harnessStashBody)
      .kerning(Theme.Layout.harnessStashSkillKerning)
      + body
  }

  private var deleteButton: some View {
    Button(action: onDelete) {
      actionLabel(
        .trash, width: Theme.Layout.harnessStashActionGlyph,
        color: isDeleteHovered ? Color.theme.danger : Color.theme.textMuted,
        fill: isDeleteHovered ? Color.theme.tintRed : .clear,
        border: isDeleteHovered ? Color.theme.harnessStashDeleteBorder : .clear)
    }
    .buttonStyle(.plain)
    .help(l10n.string(.harnessStashDelete))
    .accessibilityLabel(l10n.string(.harnessStashDelete))
    .onHover { isDeleteHovered = $0 }
  }

  private var sendButton: some View {
    let isProminent = canSend && (isSelected || isSendHovered)
    return Button(action: onSend) {
      actionLabel(
        .arrowUp, width: Theme.Layout.harnessComposerSendGlyphSize,
        color: isProminent ? Color.theme.onAccent : Color.theme.harnessSendIdleFg,
        fill: isProminent ? Color.theme.accentPrimary : Color.theme.harnessSendIdleBg,
        border: isProminent ? .clear : Color.theme.harnessStashSendBorder
      )
      .opacity(canSend ? (isSendHovered ? Theme.Opacity.pressed : 1) : Theme.Opacity.disabled)
    }
    .buttonStyle(.plain)
    .disabled(!canSend)
    .help(sendLabel)
    .accessibilityLabel(sendLabel)
    .onHover { isSendHovered = $0 }
  }

  private func actionLabel(
    _ kind: MarkGlyphKind, width: CGFloat, color: Color, fill: Color, border: Color
  ) -> some View {
    let shape = RoundedRectangle(cornerRadius: Theme.Layout.harnessComposerActionButtonRadius)
    return MarkGlyph(kind: kind, width: width, color: color)
      .frame(
        width: Theme.Layout.harnessComposerActionButtonSize,
        height: Theme.Layout.harnessComposerActionButtonSize
      )
      .background(shape.fill(fill))
      .overlay(shape.strokeBorder(border, lineWidth: Theme.Stroke.hairline))
      .contentShape(Rectangle())
  }
}

extension View {
  /// 項目カードの面と枠（表示中・編集中で共通の器）。枠は内側の余白の外に置く。
  func harnessStashCardSurface(fill: Color, border: Color) -> some View {
    let shape = RoundedRectangle(cornerRadius: Theme.Layout.harnessStashCardRadius)
    return padding(Theme.Stroke.hairline)
      .background(shape.fill(fill))
      .overlay(shape.strokeBorder(border, lineWidth: Theme.Stroke.hairline))
  }
}
