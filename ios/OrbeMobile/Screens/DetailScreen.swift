import SwiftUI

struct DetailScreen: View {
  let subject: Subject

  @Environment(AppState.self) private var state
  @State private var last: Detail?

  private var isOpen: Bool {
    state.path.contains { route in
      if case .detail(let opened) = route { opened == subject } else { false }
    }
  }

  // 一覧へ戻るアニメーションの間は、開いていたときの中身を出し続ける。
  private var detail: Detail? { isOpen ? state.shownDetail(of: subject) : last }

  var body: some View {
    let detail = detail
    VStack(spacing: 0) {
      if let detail {
        ScreenHeader(detail.header)
        switch detail.body {
        case .request(let request, let content, let ending):
          RequestView(request: request, content: content, ending: ending).id(request)
        case .content(let content, let footer):
          DetailContentView(content: content, footer: footer)
        case .start(let start):
          StartView(start: start, ref: StartRef(mac: subject.mac, id: start.id))
        }
      } else {
        ScreenHeader("")
        DetailContentView(content: .message("この会話は閉じられています。"), footer: nil)
      }
    }
    .environment(\.outage, state.macs.all[subject.mac]?.outage)
    .task(id: detail?.sources) {
      await withTaskGroup { group in
        for source in detail?.sources ?? [] {
          group.addTask { await state.macs.keepReading(source) }
        }
      }
    }
    .onChange(of: detail, initial: true) {
      last = detail
      if isOpen { state.shown = detail.map { (subject, $0) } }
    }
    .onChange(of: isOpen && state.hasGone(subject), initial: true) { _, hasGone in
      if hasGone { state.path = [] }
    }
  }
}

private struct RequestView: View {
  let request: RequestRef
  let content: RequestContent
  let ending: String?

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
    case .questions(let questions):
      QuestionsView(
        request: request, folder: questions.folder, questions: questions.items,
        choices: questions.choices, ending: ending)
    case .permission(let permission):
      ScreenBody(top: 14, side: 20, bottom: 20) { PermissionView(permission: permission) }
      choices
    case .plan(let plan):
      ScreenBody(top: 12, side: 20, bottom: 24) { PlanView(plan: plan) }
      choices
    }
  }

  @ViewBuilder private var choices: some View {
    if let ending {
      StateFooter(text: ending)
    } else {
      ChoicesFooter(request: request, content: content)
    }
  }
}

private struct PlanView: View {
  let plan: Plan

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      if let folder = plan.folder { FolderLine(folder: folder) }
      MarkdownView(source: plan.body.text, style: .plan)
      if plan.body.isTruncated { OmissionLine() }
    }
  }
}
