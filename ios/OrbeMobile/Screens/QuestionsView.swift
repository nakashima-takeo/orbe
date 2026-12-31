import SwiftUI

struct QuestionsView: View {
  private static let topID = "top"

  let request: RequestRef
  let folder: String?
  let questions: [Question]
  let choices: [Choice]
  let ending: String?

  @Environment(AppState.self) private var state

  private var draft: QuestionDraft {
    get { state[draft: request, questions] }
    nonmutating set { state[draft: request, questions] = newValue }
  }

  var body: some View {
    tabs
    ScrollViewReader { proxy in
      ScreenBody(top: 16, side: 20, bottom: 20) {
        VStack(alignment: .leading, spacing: 16) {
          if let folder { FolderLine(folder: folder) }
          QuestionText(text: draft.current.body)
          if draft.current.allowsMultiple {
            Text("複数選択できます。")
              .textStyle(14, line: 21)
              .foregroundStyle(Palette.textSecondary)
          }
          QuestionOptions(draft: Bindable(state)[draft: request, questions])
            .id(draft.index)
            .padding(.horizontal, -8)
            .disabled(ending != nil || state.isSending(.answer(request)))
        }
        .id(Self.topID)
      }
      .onGeometryChange(for: CGFloat.self) {
        $0.size.height
      } action: { old, new in
        if new < old { showFreeText(proxy) }
      }
      .onChange(of: draft.freeText) { showFreeText(proxy) }
      .onChange(of: draft.isPicked(.freeText)) { showFreeText(proxy) }
      .onChange(of: draft.index) {
        proxy.scrollTo(Self.topID, anchor: .top)
      }
    }
    if let ending { StateFooter(text: ending) } else { footer }
  }

  private func showFreeText(_ proxy: ScrollViewProxy) {
    if draft.isPicked(.freeText) { proxy.scrollTo(QuestionOptions.freeTextID, anchor: .bottom) }
  }

  private var tabs: some View {
    ScrollViewReader { proxy in
      ScrollView(.horizontal) {
        HStack(spacing: 20) {
          ForEach(draft.questions.indices, id: \.self) { index in
            let isCurrent = index == draft.index
            Button {
              state.move(&draft, to: index, for: request)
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
      OperationFailureLine(operation: .answer(request))
      HStack(spacing: 8) {
        ForEach(choices) { choice in
          Button(choice.label) { Task { await state.choose(choice, for: request) } }
            .buttonStyle(ActionButtonStyle(style: .plain))
        }
        Spacer()
        Button(advanceLabel) {
          if let next = draft.next {
            state.move(&draft, to: next, for: request)
          } else {
            Task { await state.submit(questions, to: request) }
          }
        }
        .buttonStyle(ActionButtonStyle(style: .primary, minWidth: 150))
        .disabled(!draft.canAdvance)
      }
      .sending(state.isSending(.answer(request)))
    }
  }

  private var advanceLabel: String {
    if draft.next == nil, state.failure(of: .answer(request)) != nil { return "再試行" }
    return draft.isLast ? "回答を送信" : "次へ"
  }
}

private struct QuestionText: View {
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
          isSelected: draft.isPicked(.option(option.id))
        ) {
          draft.pick(.option(option.id))
        }
      }
      if question.allowsFreeText {
        let isWriting = draft.isPicked(.freeText)
        QuestionOptionRow(
          mark: "+", label: "その他（自由入力）", description: "", isSelected: isWriting
        ) {
          draft.pick(.freeText)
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
