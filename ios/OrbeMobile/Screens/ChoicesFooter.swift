import SwiftUI

struct ChoicesFooter: View {
  let request: RequestRef
  let content: RequestContent

  @Environment(AppState.self) private var state
  @State private var revising: Choice?

  private var isSending: Bool { state.isSending(.answer(request)) }

  var body: some View {
    ScreenFooter {
      OperationFailureLine(operation: .answer(request))
      if let revising {
        Composer(
          placeholder: "修正内容を入力…", text: Bindable(state)[revision: request], isSending: isSending
        ) {
          await state.choose(
            revising, for: request,
            text: state[revision: request].trimmingCharacters(in: .whitespacesAndNewlines))
        }
      } else {
        // 説明の長い選択肢があり、画面の半分に収まらないときは、並び全体をスクロールする。
        ViewThatFits(in: .vertical) {
          buttons
          ScrollView { buttons }
        }
        .disabled(isSending)
      }
    }
  }

  private var buttons: some View {
    VStack(spacing: 8) {
      ForEach(content.choices) { choice in
        Button {
          if choice.requiresText {
            revising = choice
          } else {
            Task { await state.choose(choice, for: request) }
          }
        } label: {
          ChoiceLabel(choice: choice).sending(state.isSending(choice, for: request))
        }
        .buttonStyle(ActionButtonStyle(style: content.style(of: choice)))
      }
    }
  }
}

private struct ChoiceLabel: View {
  let choice: Choice

  var body: some View {
    VStack(spacing: 5) {
      Text(choice.label)
      if let description = choice.description {
        Text(description)
          .textStyle(13, line: 19)
          .multilineTextAlignment(.leading)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }
}
