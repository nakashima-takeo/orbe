import SwiftUI

struct ChoicesFooter: View {
  let request: RequestRef
  let content: RequestContent
  let choices: [Choice]

  @Environment(AppState.self) private var state
  @State private var writing: Choice?
  @State private var hasFailed = false

  var body: some View {
    ScreenFooter {
      VStack(spacing: 0) {
        if hasFailed { FailureLine(text: Self.failure) }
        if let writing {
          Composer(placeholder: "修正内容を入力…") { choose(writing, text: $0) }
        } else {
          VStack(spacing: 8) {
            ForEach(choices) { choice in
              Button(choice.label) {
                if choice.requiresText { writing = choice } else { choose(choice) }
              }
              .buttonStyle(ActionButtonStyle(style: content.style(of: choice)))
            }
          }
        }
      }
    }
  }

  private func choose(_ choice: Choice, text: String? = nil) {
    hasFailed = !state.choose(choice, for: request, content, text: text)
  }

  static let failure = "回答を送信できませんでした。通信状況を確認してください。"
}
