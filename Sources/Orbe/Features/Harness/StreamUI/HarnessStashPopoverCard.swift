import SwiftUI

/// Stash ポップオーバーの中身（項目カードの一覧・その場編集・下端の追加の行）。器（`GlassPanel`）と位置は
/// `HarnessAnchoredPopoverOverlay` が与える。
struct HarnessStashPopoverCard: View {
  @Bindable var model: HarnessStashPopoverModel
  /// 器に許す最大の高さ。一覧は追加の行を引いた残りと `310pt` の小さい方で内部スクロールする。
  let maxHeight: CGFloat
  @FocusState private var focused: Bool
  @State private var listHeight: CGFloat = 0
  @State private var addBarHeight: CGFloat = 0
  @State private var isAddRowHovered = false
  @Environment(\.localization) private var l10n

  var body: some View {
    VStack(spacing: 0) {
      list
      addBar
        .onGeometryChange(for: CGFloat.self) {
          $0.size.height
        } action: {
          addBarHeight = $0
        }
    }
    .padding(Theme.Stroke.hairline)
    .background(MouseMovedDetector { model.modality = .pointer })
    .focusable()
    .focusEffectDisabled()
    .focused($focused)
    .harnessPopoverKeyCapture(
      hasField: false,
      isEditing: model.editedRow != nil,
      onMove: { model.move($0) },
      onJump: { model.jump($0) },
      onActivate: { model.activate() },
      onForward: { model.openSelected() },
      onEscape: { model.onDismiss?() }
    )
    .onKeyPress(keys: [.return]) { press in
      let input = KeyInput(press)
      guard model.editedRow != nil, input.modifiers == .command else { return .ignored }
      if !input.isRepeat { model.submitEditing() }
      return .handled
    }
    .simultaneousGesture(TapGesture().onEnded { model.focus() })
    .onChange(of: model.focusToken, initial: true) { focused = model.editedRow == nil }
    .onChange(of: model.items) { model.syncRows() }
  }

  private var list: some View {
    ScrollViewReader { proxy in
      ScrollView(.vertical) {
        VStack(spacing: Theme.Layout.harnessStashListGap) {
          if model.items.isEmpty {
            rowText(l10n.string(.harnessStashEmpty))
              .foregroundStyle(Color.theme.textMuted)
              .frame(maxWidth: .infinity)
              .padding(.horizontal, Theme.Layout.harnessStashEmptyPadX)
              .padding(.vertical, Theme.Layout.harnessStashEmptyPadY)
          }
          ForEach(model.items) { item in
            itemView(item).id(HarnessStashPopoverModel.Row.item(seq: item.seq))
          }
        }
        .padding(Theme.Layout.harnessStashListPad)
        .onGeometryChange(for: CGFloat.self) {
          $0.size.height
        } action: {
          listHeight = $0
        }
      }
      .scrollIndicators(.automatic)
      .frame(
        height: min(
          listHeight, Theme.Layout.harnessPopoverListMaxHeight,
          max(0, maxHeight - addBarHeight - Theme.Stroke.hairline * 2))
      )
      .onChange(of: model.selectedRow) { _, row in
        guard model.modality == .keyboard else { return }
        proxy.scrollTo(row)
      }
      .onChange(of: listHeight) {
        if let row = model.editedRow { proxy.scrollTo(row) }
      }
    }
  }

  @ViewBuilder
  private func itemView(_ item: HarnessStashItem) -> some View {
    let row = HarnessStashPopoverModel.Row.item(seq: item.seq)
    if model.editedRow == row {
      HarnessStashEditorView(
        model: model, maxLines: Theme.Layout.harnessStashEditorMaxLines, sendLabel: sendLabel
      )
      .padding(.horizontal, Theme.Layout.harnessStashEditorPadX)
      .padding(.vertical, Theme.Layout.harnessStashCardPadY)
      .harnessStashCardSurface(
        fill: Color.theme.surfaceInk.opacity(Theme.Opacity.harnessStashCardEditing),
        border: Color.theme.harnessComposerBorderFocus)
    } else {
      HarnessStashItemCard(
        item: item, isSelected: model.editedRow == nil && model.selectedRow == row,
        canSend: model.canSend(item), sendLabel: sendLabel,
        onSend: { model.send(seq: item.seq) }, onDelete: { model.remove(seq: item.seq) }
      )
      .onHover { inside in if inside { model.hover(row) } }
      .onTapGesture { model.beginEditing(row) }
    }
  }

  private var addBar: some View {
    VStack(spacing: 0) {
      Rectangle().fill(Color.theme.harnessStashDivider).frame(height: Theme.Stroke.hairline)
      Group {
        if model.editedRow == .add {
          HarnessStashEditorView(model: model, maxLines: addMaxLines, sendLabel: sendLabel)
            .padding(.horizontal, Theme.Layout.harnessStashAddRowPadX)
            .padding(.vertical, Theme.Layout.harnessStashAddRowPadY)
        } else {
          addRow
        }
      }
      .padding(.horizontal, Theme.Layout.harnessStashAddBarPadX)
      .padding(.vertical, Theme.Layout.harnessStashAddBarPadY)
    }
  }

  /// 追加欄の最大の行数。追加欄は一覧と違って器の中でスクロールしないため、ボタンまで器に収まる行数に抑える。
  private var addMaxLines: Int {
    let nonEditorHeight =
      Theme.Stroke.hairline * 3
      + (Theme.Layout.harnessStashAddBarPadY + Theme.Layout.harnessStashAddRowPadY) * 2
      + Theme.Layout.harnessStashEditorGap + Theme.Layout.harnessStashMiniButtonHeight
    let fitting = Int((maxHeight - nonEditorHeight) / HarnessStashEditorView.lineHeight)
    return min(max(fitting, 1), Theme.Layout.harnessStashEditorMaxLines)
  }

  private func rowText(_ text: String) -> some View {
    Text(text)
      .font(Font.theme.harnessStashRow)
      .frame(
        height: Theme.Typography.harnessStashRow.pointSize
          * Theme.Typography.harnessStashRowLineHeight)
  }

  private var addRow: some View {
    let isSelected = model.editedRow == nil && model.selectedRow == .add
    let foreground =
      isSelected || isAddRowHovered ? Color.theme.textPrimary : Color.theme.textMuted
    return Button {
      model.beginEditing(.add)
    } label: {
      HStack(spacing: Theme.Layout.harnessStashAddRowGap) {
        MarkGlyph(kind: .plus, width: Theme.Layout.harnessStashAddGlyph, color: foreground)
        rowText(l10n.string(.harnessStashAddRow))
          .foregroundStyle(foreground)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, Theme.Layout.harnessStashAddRowPadX)
      .padding(.vertical, Theme.Layout.harnessStashAddRowPadY)
      .background(
        RoundedRectangle(cornerRadius: Theme.Layout.harnessStashAddRowRadius)
          .fill(
            isSelected
              ? Color.theme.selectionFill
              : Color.theme.surfaceInk.opacity(
                isAddRowHovered ? Theme.Opacity.harnessStashCardHover : 0))
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { inside in
      isAddRowHovered = inside
      if inside { model.hover(.add) }
    }
  }

  /// 送ると予約になる間は、送信先を示す。
  private var sendLabel: String {
    l10n.string(model.stream.queuesHumanInput ? .harnessStashSendToQueue : .harnessStashSend)
  }
}

/// 項目の編集欄と、下端の追加欄（複数行の入力欄と右寄せのボタン列）。
private struct HarnessStashEditorView: View {
  @Bindable var model: HarnessStashPopoverModel
  let maxLines: Int
  let sendLabel: String
  @Environment(\.localization) private var l10n

  static let lineHeight =
    Theme.Typography.harnessStashBody.pointSize * Theme.Typography.harnessStashBodyLineHeight
  private static let metrics = MessageTextView.Metrics(
    font: Theme.Typography.harnessStashBody, height: lineHeight, lineHeight: lineHeight,
    leading: 0, trailing: 0)

  var body: some View {
    let isAdding = model.editedRow == .add
    VStack(spacing: Theme.Layout.harnessStashEditorGap) {
      OverlayTextEditor(
        text: $model.editedText,
        placeholder: isAdding ? l10n.string(.harnessStashAddPlaceholder) : "",
        accessibilityLabel: l10n.string(isAdding ? .harnessStashAddRow : .harnessStashEditField),
        metrics: Self.metrics,
        minHeight: Theme.Layout.harnessStashEditorMinHeight,
        maxLines: maxLines,
        placeholderColor: Theme.Color.harnessTextSubtle,
        focusToken: model.focusToken,
        onTextView: { model.editorTextView = $0 },
        onEscape: { model.cancelEditing() }
      )
      HStack(spacing: Theme.Layout.harnessStashButtonGap) {
        Spacer(minLength: 0)
        HarnessStashEditorButton(label: l10n.string(.harnessStashClose)) { model.cancelEditing() }
        if isAdding {
          HarnessStashEditorButton(
            label: l10n.string(.harnessStashAdd), isPrimary: true,
            isEnabled: model.canSubmitEditing, action: model.submitEditing)
        } else {
          HarnessStashEditorButton(
            label: l10n.string(.harnessStashSave), isEnabled: model.hasEditedText,
            action: model.commitEditing)
          HarnessStashEditorButton(
            label: sendLabel, isPrimary: true, glyph: .arrowUp,
            help: l10n.format(.harnessStashSendShortcutHelp, sendLabel),
            isEnabled: model.canSubmitEditing, action: model.submitEditing)
        }
      }
    }
  }
}

private struct HarnessStashEditorButton: View {
  let label: String
  var isPrimary = false
  var glyph: MarkGlyphKind?
  var help: String?
  var isEnabled = true
  let action: () -> Void
  @State private var isHovered = false

  var body: some View {
    let foreground = foreground
    Button(action: action) {
      HStack(spacing: Theme.Layout.harnessStashMiniButtonGap) {
        if let glyph {
          MarkGlyph(
            kind: glyph, width: Theme.Layout.harnessStashMiniButtonGlyph, color: foreground
          )
          .frame(width: Theme.Layout.harnessStashMiniButtonGlyphBox)
        }
        Text(label)
          .font(isPrimary ? Font.theme.harnessStashButtonStrong : Font.theme.harnessStashButton)
          .foregroundStyle(foreground)
      }
      .padding(.horizontal, Theme.Layout.harnessStashMiniButtonPadX)
      .frame(height: Theme.Layout.harnessStashMiniButtonHeight)
      .background(
        RoundedRectangle(cornerRadius: Theme.Layout.harnessStashMiniButtonRadius).fill(fill)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(!isEnabled)
    .opacity(isEnabled || isPrimary ? 1 : Theme.Opacity.disabled)
    .help(help ?? "")
    .onHover { isHovered = $0 }
  }

  private var foreground: Color {
    if isPrimary { return isEnabled ? Color.theme.onAccent : Color.theme.harnessSendIdleFg }
    return isHovered ? Color.theme.textPrimary : Color.theme.textMuted
  }

  /// 押せない主ボタンは、入力欄の送信ボタンと同じ待機中の配色にする。
  private var fill: Color {
    if isPrimary {
      return isEnabled
        ? Color.theme.accentPrimary.opacity(isHovered ? Theme.Opacity.pressed : 1)
        : Color.theme.harnessSendIdleBg
    }
    return Color.theme.surfaceInk.opacity(
      isHovered ? Theme.Opacity.harnessStashMiniButtonHover : 0)
  }
}
