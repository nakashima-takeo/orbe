import SwiftUI

struct QuestionsView: View {
  let request: RequestRef
  let content: RequestContent
  let questions: [Question]

  @Environment(AppState.self) private var state
  @State private var choiceHasFailed = false

  private var draft: QuestionDraft {
    get { state[draft: request, questions] }
    nonmutating set { state[draft: request, questions] = newValue }
  }

  var body: some View {
    tabs
    ScrollViewReader { proxy in
      ScreenBody(top: 16, side: 20, bottom: 20) {
        VStack(alignment: .leading, spacing: 16) {
          QuestionText(text: draft.current.body)
          QuestionOptions(draft: Bindable(state)[draft: request, questions])
            .id(draft.index)
            .padding(.horizontal, -8)
        }
      }
      .onGeometryChange(for: CGFloat.self) {
        $0.size.height
      } action: { old, new in
        if new < old { showFreeText(proxy) }
      }
      .onChange(of: draft.freeText) { showFreeText(proxy) }
      .onChange(of: draft.pick) { showFreeText(proxy) }
      .onChange(of: draft.index) {
        choiceHasFailed = false
        proxy.scrollTo(QuestionText.id, anchor: .top)
      }
    }
    footer
  }

  private func showFreeText(_ proxy: ScrollViewProxy) {
    if draft.pick == .freeText { proxy.scrollTo(QuestionOptions.freeTextID, anchor: .bottom) }
  }

  private var tabs: some View {
    ScrollViewReader { proxy in
      ScrollView(.horizontal) {
        HStack(spacing: 20) {
          ForEach(draft.questions.indices, id: \.self) { index in
            let isCurrent = index == draft.index
            Button {
              draft.move(to: index)
            } label: {
              UnderlinedTab(title: draft.questions[index].header, isSelected: isCurrent) {
                if draft.isAnswered(at: index) {
                  Icon(.check, size: 16, color: Palette.accentBright, label: "回答済み")
                }
              }
            }
            .buttonStyle(RowButtonStyle())
            .accessibilityAddTraits(isCurrent ? .isSelected : [])
          }
        }
      }
      .onChange(of: draft.index, initial: true) { proxy.scrollTo(draft.index) }
    }
    .scrollIndicators(.hidden)
    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    .padding(.bottom, 1)
    .overlay(alignment: .bottom) { SeparatorLine() }
    .padding(.horizontal, 20)
  }

  private var footer: some View {
    ScreenFooter {
      VStack(spacing: 0) {
        if draft.hasFailed || choiceHasFailed { FailureLine(text: ChoicesFooter.failure) }
        HStack(spacing: 8) {
          ForEach(content.choices) { choice in
            Button(choice.label) {
              choiceHasFailed = !state.choose(choice, for: request, content)
            }
            .buttonStyle(ActionButtonStyle(style: .plain))
          }
          Spacer()
          Button(advanceLabel) {
            if let next = draft.next {
              draft.move(to: next)
            } else {
              state.submit(&draft, to: request)
            }
          }
          .buttonStyle(ActionButtonStyle(style: .primary, minWidth: 150))
          .disabled(!draft.canAdvance)
        }
      }
    }
  }

  private var advanceLabel: String {
    if draft.hasFailed { return "再試行" }
    return draft.isLast ? "回答を送信" : "次へ"
  }
}

private struct QuestionText: View {
  static let id = "question"

  let text: String

  var body: some View {
    let paragraphs = text.split(separator: /\n\s*\n/).map(String.init)
    VStack(alignment: .leading, spacing: 9) {
      ForEach(paragraphs.indices, id: \.self) { index in
        if index == paragraphs.count - 1 {
          Text(paragraphs[index])
            .textStyle(17, line: 25, weight: .semibold)
            .padding(.top, index == 0 ? 0 : 5)
        } else {
          Text(paragraphs[index])
            .textStyle(15, line: 23)
            .foregroundStyle(Palette.textSecondary)
        }
      }
    }
    .id(Self.id)
  }
}

private struct QuestionOptions: View {
  static let freeTextID = "freeText"

  @Binding var draft: QuestionDraft

  @State private var hasWritten = false

  var body: some View {
    let question = draft.current
    VStack(spacing: 6) {
      ForEach(question.options.indices, id: \.self) { index in
        let option = question.options[index]
        QuestionOptionRow(
          mark: "\(index + 1)", label: option.label, description: option.description,
          isSelected: draft.pick == .option(option.id)
        ) {
          draft.pick = .option(option.id)
        }
      }
      if question.allowsFreeText {
        let isWriting = draft.pick == .freeText
        QuestionOptionRow(
          mark: "+", label: "その他（自由入力）", description: "", isSelected: isWriting
        ) {
          draft.pick = .freeText
        }
        .onChange(of: isWriting) { hasWritten = true }
        // 入力欄の場所を詰めると、末尾まで動かしていた画面が、選び直した時に動く。
        if isWriting || hasWritten {
          MultilineField(placeholder: "回答を入力…", label: "回答", text: $draft.freeText)
            .padding(.vertical, 11)
            .padding(.horizontal, 14)
            .background(.black.opacity(0.25), in: .rect(cornerRadius: 13, style: .circular))
            .overlay {
              RoundedRectangle(cornerRadius: 13, style: .circular)
                .strokeBorder(Palette.inputBorder, lineWidth: 1)
            }
            .padding(.top, 2)
            .id(Self.freeTextID)
            .opacity(isWriting ? 1 : 0)
            .disabled(!isWriting)
        }
      }
    }
  }
}

private struct QuestionOptionRow: View {
  let mark: String
  let label: String
  let description: String
  let isSelected: Bool
  let pick: () -> Void

  var body: some View {
    Button(action: pick) {
      HStack(alignment: .top, spacing: 11) {
        Text(mark)
          .textStyle(14, line: 22, isMono: true)
          .foregroundStyle(Palette.textMuted)
        VStack(alignment: .leading, spacing: 3) {
          Text(label).textStyle(16, line: 22, weight: .semibold)
          if !description.isEmpty {
            Text(description)
              .textStyle(14, line: 20)
              .foregroundStyle(Palette.textSecondary)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        Icon(.check, size: 16, color: Palette.accentBright)
          .padding(.top, 3)
          .opacity(isSelected ? 1 : 0)
      }
      .multilineTextAlignment(.leading)
      .padding(.vertical, 13)
      .padding(.horizontal, 14)
      .background(
        isSelected ? Palette.selection : Palette.surfaceFaint,
        in: .rect(cornerRadius: 14, style: .circular))
    }
    .buttonStyle(RowButtonStyle())
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }
}
