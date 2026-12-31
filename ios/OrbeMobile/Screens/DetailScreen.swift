import SwiftUI

struct DetailScreen: View {
  let subject: Subject
  let draft: QuestionDraft?

  @Environment(AppState.self) private var state
  @State private var shown: Detail?

  private var isOpen: Bool {
    state.path.contains { route in
      if case .detail(let opened, _) = route { opened == subject } else { false }
    }
  }

  var body: some View {
    let current = Detail(subject, in: state.macs)
    VStack(spacing: 0) {
      // 一覧へ戻るアニメーションの間は、開いていたときの中身を出し続ける。
      if let detail = isOpen ? current : shown {
        ScreenHeader(detail.header)
        switch detail.body {
        case .request(let request, let content):
          RequestView(request: request, content: content, draft: draft).id(request)
        case .content(let content, let footer):
          DetailContentView(content: content, footer: footer)
        }
      }
    }
    .onChange(of: current, initial: true) {
      if isOpen { shown = current }
    }
  }
}

private struct RequestView: View {
  let request: RequestRef
  let content: RequestContent
  let draft: QuestionDraft?

  var body: some View {
    switch content {
    case .questions(let questions, let choices):
      QuestionsView(
        request: request, content: content, choices: choices,
        draft: draft ?? QuestionDraft(questions))
    case .permission(let permission):
      ScreenBody(top: 14, side: 20, bottom: 20) { PermissionView(permission: permission) }
      ChoicesFooter(request: request, content: content, choices: permission.choices)
    case .plan(let markdown, let choices):
      ScreenBody(top: 12, side: 20, bottom: 24) { MarkdownView(source: markdown, style: .plan) }
      ChoicesFooter(request: request, content: content, choices: choices)
    }
  }
}
