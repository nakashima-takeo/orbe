import SwiftUI

struct DetailScreen: View {
  let subject: Subject

  @Environment(AppState.self) private var state
  @State private var shown: Detail?

  private var isOpen: Bool {
    state.path.contains { route in
      if case .detail(let opened) = route { opened == subject } else { false }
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
          RequestView(request: request, content: content).id(request)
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

  @State private var isAcceptingAnswers = false

  var body: some View {
    VStack(spacing: 0) { answers }
      .allowsHitTesting(isAcceptingAnswers)
      .task {
        try? await Task.sleep(for: .milliseconds(350))
        isAcceptingAnswers = true
      }
  }

  @ViewBuilder private var answers: some View {
    switch content {
    case .questions(let questions, _):
      QuestionsView(request: request, content: content, questions: questions)
    case .permission(let permission):
      ScreenBody(top: 14, side: 20, bottom: 20) { PermissionView(permission: permission) }
      ChoicesFooter(request: request, content: content)
    case .plan(let markdown, _):
      ScreenBody(top: 12, side: 20, bottom: 24) { MarkdownView(source: markdown, style: .plan) }
      ChoicesFooter(request: request, content: content)
    }
  }
}
