import SwiftUI

/// 確認カードの質問型コンテンツ（質問本文・枠なし 2 段選択肢・常設「その他」自由入力・下端 1 行操作）。
struct HarnessInquiryQuestionView: View {
  let inquiryId: String
  let questions: [HarnessUserQuestion]
  let model: HarnessInquiryDockModel
  let stream: HarnessStreamModel

  @Environment(\.localization) private var localization
  @Environment(\.chromeFontResolver) private var fontResolver
  @State private var hoveredRowIndex: Int?

  private static let maxQuestionBytes = 8 * 1024
  private static let maxQuestionLines = 100
  private static let questionBodyLineHeight: CGFloat = 1.5
  private static let checkboxBorderWidth: CGFloat = 1.3

  private static let otherFieldMetrics = MessageTextView.Metrics(
    font: Theme.Typography.harnessInquiryOtherInput,
    height: Theme.Layout.harnessInquiryOtherHeight,
    lineHeight: Theme.Layout.harnessInquiryOtherLineHeight,
    leading: Theme.Space.step,
    trailing: Theme.Space.step
  )

  var body: some View {
    let draft = model.questionDraft(for: inquiryId, count: questions.count)
    if questions.indices.contains(draft.currentQuestionIndex) {
      let question = questions[draft.currentQuestionIndex]
      let itemDraft = draft.items[draft.currentQuestionIndex]
      VStack(alignment: .leading, spacing: Theme.Layout.harnessInquiryCardGap) {
        questionBodyView(question.question, questionIndex: draft.currentQuestionIndex)
        optionsList(
          question: question,
          itemDraft: itemDraft,
          questionIndex: draft.currentQuestionIndex
        )
        HarnessInquiryQuestionFooterView(
          inquiryId: inquiryId,
          questions: questions,
          currentIndex: draft.currentQuestionIndex,
          model: model,
          stream: stream
        )
      }
    }
  }

  private func optionsList(
    question: HarnessUserQuestion,
    itemDraft: HarnessInquiryDockModel.QuestionItemDraft,
    questionIndex: Int
  ) -> some View {
    let otherIdx = question.options.count
    let highlightedIndex =
      question.multiSelect ? itemDraft.cursorIndex : itemDraft.selectedOptionIndex
    let listOutset = Theme.Layout.harnessInquiryOptionPadX - Theme.Space.hair
    return ScrollViewReader { proxy in
      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 1) {
          ForEach(question.options.indices, id: \.self) { idx in
            optionRow(
              OptionRowData(
                index: idx,
                label: HarnessTextSanitizer.sanitizeTitle(question.options[idx].label),
                description: HarnessTextSanitizer.sanitizeTitle(question.options[idx].description),
                isMulti: question.multiSelect,
                isSelected: isRowHighlighted(idx, multi: question.multiSelect, draft: itemDraft),
                isChecked: itemDraft.checkedIndices.contains(idx),
                action: {
                  if question.multiSelect {
                    model.toggleMultiOption(at: idx, focusOtherIfChecked: false)
                  } else {
                    model.selectSingleOption(at: idx, focusOtherIfSelected: false)
                  }
                }
              )
            )
            .id(idx)
          }
          otherOptionRow(
            otherIndex: otherIdx,
            question: question,
            itemDraft: itemDraft,
            questionIndex: questionIndex
          )
          .id(otherIdx)
        }
      }
      .onChange(of: questionIndex) { _, _ in
        if let highlightedIndex {
          proxy.scrollTo(highlightedIndex)
        } else {
          proxy.scrollTo(0, anchor: .top)
        }
      }
      .onChange(of: highlightedIndex) { _, target in
        if let target {
          proxy.scrollTo(target)
        }
      }
      .onChange(of: model.isOtherInputAvailable) { _, available in
        if available {
          proxy.scrollTo(otherIdx, anchor: .bottom)
        }
      }
    }
    .frame(maxHeight: Theme.Layout.harnessInquiryOptionsMaxHeight)
    .fixedSize(horizontal: false, vertical: true)
    .padding(.horizontal, -listOutset)
  }

  private struct OptionRowData {
    let index: Int
    let label: String
    let description: String
    let isMulti: Bool
    let isSelected: Bool
    let isChecked: Bool
    let action: () -> Void
  }

  private func optionRow(_ data: OptionRowData) -> some View {
    Button(action: data.action) {
      HStack(alignment: .top, spacing: Theme.Space.step) {
        rowLeadingIndicator(
          index: data.index, isMulti: data.isMulti,
          isSelected: data.isSelected, isChecked: data.isChecked)
        VStack(alignment: .leading, spacing: 1) {
          fontResolver.text(data.label, base: Theme.Typography.harnessInquiryOptionLabel)
            .font(Font.theme.harnessInquiryOptionLabel)
            .foregroundStyle(Color.theme.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
          if !data.description.isEmpty {
            fontResolver.text(data.description, base: Theme.Typography.harnessInquiryDescription)
              .font(Font.theme.harnessInquiryDescription)
              .foregroundStyle(Color.theme.textMuted)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if !data.isMulti, data.isSelected {
          MarkGlyph(
            kind: .success,
            width: Theme.Layout.harnessInquiryOptionCheckSize,
            color: Color.theme.accentBright
          )
          .padding(.top, Theme.Space.hair)
        }
      }
      .padding(.horizontal, Theme.Layout.harnessInquiryOptionPadX)
      .padding(.vertical, Theme.Layout.harnessInquiryOptionPadY)
      .background(rowBackground(index: data.index, isSelected: data.isSelected))
      .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessInquiryOptionRadius))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover {
      hoveredRowIndex = $0 ? data.index : (hoveredRowIndex == data.index ? nil : hoveredRowIndex)
    }
  }

  private func otherOptionRow(
    otherIndex: Int,
    question: HarnessUserQuestion,
    itemDraft: HarnessInquiryDockModel.QuestionItemDraft,
    questionIndex: Int
  ) -> some View {
    let isHighlighted = isRowHighlighted(otherIndex, multi: question.multiSelect, draft: itemDraft)
    let isChecked = itemDraft.checkedIndices.contains(otherIndex)
    let showsInput = question.multiSelect ? isChecked : itemDraft.selectedOptionIndex == otherIndex
    let leadingWidth =
      question.multiSelect
      ? Theme.Layout.harnessInquiryCheckboxSize
      : Theme.Layout.harnessInquiryOptionNumWidth

    return VStack(alignment: .leading, spacing: 5) {
      Button {
        if question.multiSelect {
          model.toggleMultiOption(at: otherIndex, focusOtherIfChecked: true)
        } else {
          model.selectSingleOption(at: otherIndex, focusOtherIfSelected: true)
        }
      } label: {
        HStack(alignment: .top, spacing: Theme.Space.step) {
          rowLeadingIndicator(
            index: otherIndex, isMulti: question.multiSelect,
            isSelected: isHighlighted, isChecked: isChecked
          )
          Text(localization.string(.harnessInquiryOtherLabel))
            .font(Font.theme.harnessInquiryOptionLabel)
            .foregroundStyle(Color.theme.textPrimary)
            .frame(maxWidth: .infinity, alignment: .leading)
          if !question.multiSelect, isHighlighted {
            MarkGlyph(
              kind: .success,
              width: Theme.Layout.harnessInquiryOptionCheckSize,
              color: Color.theme.accentBright
            )
            .padding(.top, Theme.Space.hair)
          }
        }
        .padding(.horizontal, Theme.Layout.harnessInquiryOptionPadX)
        .padding(.top, Theme.Layout.harnessInquiryOptionPadY)
        .padding(.bottom, showsInput ? 0 : Theme.Layout.harnessInquiryOptionPadY)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)

      if showsInput {
        otherInputField(itemDraft: itemDraft, questionIndex: questionIndex)
          .padding(
            .leading, Theme.Layout.harnessInquiryOptionPadX + leadingWidth + Theme.Space.step
          )
          .padding(.trailing, Theme.Layout.harnessInquiryOptionPadX)
          .padding(.bottom, Theme.Layout.harnessInquiryOptionPadY)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(rowBackground(index: otherIndex, isSelected: isHighlighted))
    .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessInquiryOptionRadius))
    .onHover {
      hoveredRowIndex = $0 ? otherIndex : (hoveredRowIndex == otherIndex ? nil : hoveredRowIndex)
    }
  }

  private func otherInputField(
    itemDraft: HarnessInquiryDockModel.QuestionItemDraft,
    questionIndex: Int
  ) -> some View {
    HarnessComposerTextField(
      text: itemDraft.otherText,
      programmaticSerial: model.otherTextProgrammaticSerial,
      discardUndo: true,
      placeholder: localization.string(.harnessInquiryOtherPlaceholder),
      isEditable: true,
      maxLines: 3,
      metrics: Self.otherFieldMetrics,
      focusCoordinator: stream.focusCoordinator,
      focusSlot: .dockOther,
      onWindowAttached: { _ in stream.handleDockOtherTextViewAttached() },
      onUserTextChange: {
        model.updateOtherText($0, inquiryId: inquiryId, questionIndex: questionIndex)
      },
      onCompositionChange: { _ in },
      onCommit: { model.handleOtherTextCommit() },
      onKeyCommand: { cmd in
        cmd == .moveUp ? model.handleOtherTextMoveUp() : false
      }
    )
    .background(Color.theme.harnessCodeBg)
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Layout.harnessButtonRadius)
        .strokeBorder(
          stream.focusCoordinator.activeFocus == .dockOther
            ? Color.theme.accentFocus : Color.theme.surface2,
          lineWidth: Theme.Stroke.hairline
        )
    )
    .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessButtonRadius))
  }
}

extension HarnessInquiryQuestionView {
  private func questionBodyView(_ rawQuestion: String, questionIndex: Int) -> some View {
    let safeQuestion = HarnessTextSanitizer.sanitizeOutputResult(
      rawQuestion,
      maxBytes: Self.maxQuestionBytes,
      maxLines: Self.maxQuestionLines
    )
    return ScrollView(.vertical) {
      VStack(alignment: .leading, spacing: Theme.Space.tick) {
        fontResolver.text(safeQuestion.text, base: Theme.Typography.harnessInquiryBody)
          .font(Font.theme.harnessInquiryBody)
          .lineSpacing(
            Theme.Typography.harnessInquiryBody.extraLeading(
              lineHeight: Self.questionBodyLineHeight)
          )
          .foregroundStyle(Color.theme.textPrimary)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
        if safeQuestion.truncated {
          Text(localization.string(.harnessInquiryTruncatedContent))
            .font(Font.theme.harnessInquiryMeta)
            .foregroundStyle(Color.theme.harnessTextSubtle)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .id(questionIndex)
    .frame(maxHeight: Theme.Layout.harnessInquiryQuestionMaxHeight)
    .fixedSize(horizontal: false, vertical: true)
  }

  @ViewBuilder
  private func rowLeadingIndicator(
    index: Int,
    isMulti: Bool,
    isSelected: Bool,
    isChecked: Bool
  ) -> some View {
    if isMulti {
      ZStack {
        RoundedRectangle(cornerRadius: Theme.Layout.harnessInquiryCheckboxRadius)
          .fill(isChecked ? Color.theme.accentPrimary : Color.clear)
        RoundedRectangle(cornerRadius: Theme.Layout.harnessInquiryCheckboxRadius)
          .strokeBorder(
            isChecked ? Color.theme.accentPrimary : Color.theme.harnessTextSubtle,
            lineWidth: Self.checkboxBorderWidth
          )
        if isChecked {
          MarkGlyph(
            kind: .success,
            width: Theme.Layout.harnessWorkTrailingChevronSize,
            color: Color.theme.accentCheckStroke
          )
        }
      }
      .frame(
        width: Theme.Layout.harnessInquiryCheckboxSize,
        height: Theme.Layout.harnessInquiryCheckboxSize
      )
      .padding(.top, Theme.Space.hair)
    } else if index < 9 {
      Text(verbatim: "\(index + 1)")
        .font(Font.theme.harnessMeta.weight(isSelected ? .semibold : .regular))
        .foregroundStyle(isSelected ? Color.theme.accentBright : Color.theme.harnessTextSubtle)
        .frame(width: Theme.Layout.harnessInquiryOptionNumWidth, alignment: .center)
        .padding(.top, 1)
    } else {
      Color.clear.frame(width: Theme.Layout.harnessInquiryOptionNumWidth, height: 1)
    }
  }

  private func isRowHighlighted(
    _ index: Int,
    multi: Bool,
    draft: HarnessInquiryDockModel.QuestionItemDraft
  ) -> Bool {
    multi ? draft.cursorIndex == index : draft.selectedOptionIndex == index
  }

  private func rowBackground(index: Int, isSelected: Bool) -> Color {
    if isSelected { return Color.theme.selectionFill }
    if hoveredRowIndex == index { return Color.theme.hoverFill }
    return .clear
  }
}
