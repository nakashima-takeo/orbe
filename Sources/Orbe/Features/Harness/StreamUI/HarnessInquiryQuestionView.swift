import SwiftUI

/// 確認ドックの質問型コンテンツ（複数問タブ・単一/複数選択・常設「その他」自由入力・フッター操作）。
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

  private static let otherFieldMetrics = MessageTextView.Metrics(
    font: Theme.Typography.harnessInquiryDescription,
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
      VStack(alignment: .leading, spacing: Theme.Space.note) {
        if questions.count > 1 {
          questionTabsRow(currentIndex: draft.currentQuestionIndex)
        }
        questionBodyView(question.question, questionIndex: draft.currentQuestionIndex)

        optionsList(
          question: question,
          itemDraft: itemDraft,
          questionIndex: draft.currentQuestionIndex
        )
        footerRow(question: question, currentIndex: draft.currentQuestionIndex)
      }
    }
  }

  private func questionTabsRow(currentIndex: Int) -> some View {
    ScrollView(.horizontal) {
      HStack(spacing: Theme.Space.tick) {
        ForEach(questions.indices, id: \.self) { idx in
          let header = HarnessTextSanitizer.sanitizeTitle(questions[idx].header)
          let title = header.isEmpty ? "\(idx + 1)" : "\(idx + 1). \(header)"
          let isCurrent = idx == currentIndex
          let answered = model.isQuestionAnswered(at: idx, in: inquiryId, questions: questions)
          Button {
            model.selectQuestionTab(idx)
          } label: {
            HStack(spacing: Theme.Space.tick) {
              Text(verbatim: title)
                .font(Font.theme.harnessMeta)
                .foregroundStyle(isCurrent ? Color.theme.textPrimary : Color.theme.textMuted)
                .lineLimit(1)
                .truncationMode(.tail)
              if answered {
                MarkGlyph(
                  kind: .success,
                  width: Theme.Layout.harnessLogChevronSize,
                  color: Color.theme.success
                )
              }
            }
            .padding(.horizontal, Theme.Space.step)
            .padding(.vertical, Theme.Space.tick)
            .background(isCurrent ? Color.theme.selectionFill : Color.theme.bgSunken)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessInquiryOptionRadius))
          }
          .buttonStyle(.plain)
        }
      }
    }
    .scrollIndicators(.never)
    .padding(.leading, Theme.Layout.harnessInquiryIndent)
  }

  private func optionsList(
    question: HarnessUserQuestion,
    itemDraft: HarnessInquiryDockModel.QuestionItemDraft,
    questionIndex: Int
  ) -> some View {
    let otherIdx = question.options.count
    let highlightedIndex =
      question.multiSelect ? itemDraft.cursorIndex : itemDraft.selectedOptionIndex
    return ScrollViewReader { proxy in
      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: Theme.Space.hair) {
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
    .padding(.leading, Theme.Space.beat)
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
      HStack(alignment: .firstTextBaseline, spacing: Theme.Space.step) {
        rowLeadingIndicator(
          index: data.index, isMulti: data.isMulti,
          isSelected: data.isSelected, isChecked: data.isChecked)
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.note) {
          fontResolver.text(data.label, base: Theme.Typography.harnessInquiryBody)
            .font(Font.theme.harnessInquiryBody)
            .foregroundStyle(Color.theme.textPrimary)
            .lineLimit(1)
            .truncationMode(.tail)
          if !data.description.isEmpty {
            fontResolver.text(data.description, base: Theme.Typography.harnessInquiryDescription)
              .font(Font.theme.harnessInquiryDescription)
              .foregroundStyle(Color.theme.textMuted)
              .lineLimit(2)
          }
        }
        Spacer(minLength: 0)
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

    return VStack(alignment: .leading, spacing: Theme.Space.tick) {
      Button {
        if question.multiSelect {
          model.toggleMultiOption(at: otherIndex, focusOtherIfChecked: true)
        } else {
          model.selectSingleOption(at: otherIndex, focusOtherIfSelected: true)
        }
      } label: {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.step) {
          rowLeadingIndicator(
            index: otherIndex, isMulti: question.multiSelect,
            isSelected: isHighlighted, isChecked: isChecked
          )
          Text(localization.string(.harnessInquiryOtherLabel))
            .font(Font.theme.harnessInquiryBody)
            .foregroundStyle(Color.theme.textPrimary)
          Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)

      if showsInput {
        otherInputField(itemDraft: itemDraft, questionIndex: questionIndex)
      }
    }
    .padding(.horizontal, Theme.Layout.harnessInquiryOptionPadX)
    .padding(.vertical, Theme.Layout.harnessInquiryOptionPadY)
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
      onRegisterTextView: { stream.focusCoordinator.registerDockOther($0) },
      onUnregisterTextView: { stream.focusCoordinator.unregisterDockOther($0) },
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
      RoundedRectangle(cornerRadius: Theme.Layout.harnessInquiryOptionRadius)
        .stroke(
          stream.focusCoordinator.activeFocus == .dockOther
            ? Color.theme.accentFocus : Color.theme.surface1,
          lineWidth: Theme.Stroke.hairline
        )
    )
    .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessInquiryOptionRadius))
    .padding(.leading, Theme.Space.phrase)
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
            Theme.Typography.harnessInquiryBody.extraLeading(lineHeight: Theme.Typography.lineBody)
          )
          .foregroundStyle(Color.theme.textPrimary)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
        if safeQuestion.truncated {
          Text(localization.string(.harnessInquiryTruncatedContent))
            .font(Font.theme.harnessMeta)
            .foregroundStyle(Color.theme.harnessTextSubtle)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .id(questionIndex)
    .frame(maxHeight: Theme.Layout.harnessInquiryQuestionMaxHeight)
    .fixedSize(horizontal: false, vertical: true)
    .padding(.leading, Theme.Layout.harnessInquiryIndent)
  }

  @ViewBuilder
  private func rowLeadingIndicator(
    index: Int,
    isMulti: Bool,
    isSelected: Bool,
    isChecked: Bool
  ) -> some View {
    HStack(spacing: Theme.Space.note) {
      if index < 9 {
        Text(verbatim: "\(index + 1)")
          .font(Font.theme.harnessMeta)
          .foregroundStyle(isSelected ? Color.theme.accentBright : Color.theme.harnessTextSubtle)
          .frame(width: Theme.Layout.harnessInquiryOptionNumWidth, alignment: .leading)
      } else {
        Color.clear.frame(width: Theme.Layout.harnessInquiryOptionNumWidth, height: 1)
      }
      if isMulti {
        ZStack {
          RoundedRectangle(cornerRadius: Theme.Layout.harnessInquiryCheckboxRadius)
            .fill(isChecked ? Color.theme.accentPrimary : Color.clear)
          RoundedRectangle(cornerRadius: Theme.Layout.harnessInquiryCheckboxRadius)
            .stroke(
              isChecked ? Color.theme.accentPrimary : Color.theme.surface2,
              lineWidth: Theme.Stroke.hairline
            )
          if isChecked {
            MarkGlyph(
              kind: .success,
              width: Theme.Layout.harnessLogChevronSize,
              color: Color.theme.accentCheckStroke
            )
          }
        }
        .frame(
          width: Theme.Layout.harnessInquiryCheckboxSize,
          height: Theme.Layout.harnessInquiryCheckboxSize
        )
      }
    }
  }

  private func footerRow(question: HarnessUserQuestion, currentIndex: Int) -> some View {
    let baseHint = localization.string(
      question.multiSelect ? .harnessInquiryHintMulti : .harnessInquiryHintSingle)
    let hint =
      model.inquiries.count > 1
      ? "\(baseHint) · \(localization.string(.harnessInquiryHintTabCycle))" : baseHint
    let isLast = currentIndex >= questions.count - 1
    let buttonTitle = localization.string(isLast ? .harnessInquirySubmit : .harnessInquiryNext)
    let isEnabled = model.canTriggerPrimaryQuestionButton(
      inquiryId: inquiryId, questions: questions)

    return HStack(spacing: Theme.Space.step) {
      Text(verbatim: hint)
        .font(Font.theme.harnessMeta)
        .foregroundStyle(Color.theme.harnessTextSubtle)
        .lineLimit(1)
      Spacer(minLength: Theme.Space.step)
      Button {
        model.triggerPrimaryQuestionButton()
      } label: {
        Text(verbatim: buttonTitle)
          .font(Font.theme.harnessButtonPrimary)
          .foregroundStyle(isEnabled ? Color.theme.onAccent : Color.theme.textMuted)
          .padding(.horizontal, Theme.Layout.harnessInquiryButtonPadX)
          .frame(height: Theme.Layout.harnessInquiryButtonHeight)
          .background(isEnabled ? Color.theme.accentPrimary : Color.theme.bgSunken)
          .overlay(
            RoundedRectangle(cornerRadius: Theme.Layout.harnessButtonRadius)
              .stroke(
                isEnabled ? Color.clear : Color.theme.surface1,
                lineWidth: Theme.Stroke.hairline
              )
          )
          .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessButtonRadius))
      }
      .buttonStyle(.plain)
      .disabled(!isEnabled)
    }
    .padding(.leading, Theme.Layout.harnessInquiryIndent)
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
