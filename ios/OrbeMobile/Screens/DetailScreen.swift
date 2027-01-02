import SwiftUI

struct DetailScreen: View {
  let subject: Subject

  private struct Shown: Equatable {
    let detail: Detail
    let input: InstructionInput?
    let queue: InstructionQueue?
  }

  @Environment(AppState.self) private var state
  @State private var last: Shown?

  private var isOpen: Bool {
    state.path.contains { route in
      if case .detail(let opened) = route { opened == subject } else { false }
    }
  }

  // 一覧へ戻るアニメーションの間は、開いていたときの中身を出し続ける。
  private var shown: Shown? {
    guard isOpen else { return last }
    return state.shownDetail(of: subject).map { detail in
      Shown(
        detail: detail, input: InstructionInput(detail, in: state),
        queue: InstructionQueue(detail, in: state))
    }
  }

  var body: some View {
    let shown = shown
    let detail = shown?.detail
    VStack(spacing: 0) {
      if let shown {
        ScreenHeader(shown.detail.header)
        VStack(spacing: 0) {
          VStack(spacing: 0) { content(of: shown.detail) }
            .frame(minHeight: shown.queue?.isOpen == true ? .noticeAreaHeight : nil)
          if shown.input == nil, let queue = shown.queue {
            QueuedInstructionsBar(queue: queue, place: .aboveFooter).layoutPriority(1)
          }
        }
        if let input = shown.input {
          InstructionFooter(input: input, queue: shown.queue).layoutPriority(1)
        } else {
          footer(of: shown.detail)
        }
      } else {
        ScreenHeader("")
        DetailContentView(content: .message("この会話は閉じられています。"))
        OutageFooter()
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
    .onChange(of: shown, initial: true) { last = shown }
    .onChange(of: detail, initial: true) {
      if isOpen { state.shown = detail.map { (subject, $0) } }
    }
    .onChange(of: shown?.queue?.isOpen == true) { _, isQueueOpen in
      if !isQueueOpen { state.openQueue = nil }
    }
    .onChange(of: isOpen && state.hasGone(subject), initial: true) { _, hasGone in
      if hasGone { state.path = [] }
    }
  }

  @ViewBuilder private func content(of detail: Detail) -> some View {
    switch detail.body {
    case .request(let request, let content, let ending):
      RequestView(request: request, content: content, isEnded: ending != nil)
        .ignoringTapsOnAppear()
        .id(request)
    case .content(let content, _): DetailContentView(content: content)
    case .start(let start):
      StartView(start: start, ref: StartRef(mac: subject.mac, id: start.id))
    }
  }

  @ViewBuilder private func footer(of detail: Detail) -> some View {
    switch detail.body {
    case .request(let request, let content, nil):
      AnswerFooter(request: request, content: content).ignoringTapsOnAppear().id(request)
    case .request(_, _, let ending?): StateFooter(text: ending)
    case .content(_, .working): StateFooter(kind: .working, text: "実行中")
    case .content(_, .answerOnMac(let text)): StateFooter(kind: .waiting, text: text)
    case .content(_, .status(let text, let start)): StateFooter(text: text, dismissing: start)
    case .content(_, .reply), .content(_, nil): OutageFooter()
    case .start: EmptyView()
    }
  }
}

private struct RequestView: View {
  let request: RequestRef
  let content: RequestContent
  let isEnded: Bool

  var body: some View {
    switch content {
    case .questions(let questions):
      QuestionsView(
        request: request, folder: questions.folder, questions: questions.items, isEnded: isEnded)
    case .permission(let permission):
      ScreenBody(top: 14, side: 20, bottom: 20) { PermissionView(permission: permission) }
    case .plan(let plan):
      ScreenBody(top: 12, side: 20, bottom: 24) { PlanView(plan: plan) }
    }
  }
}

private struct AnswerFooter: View {
  let request: RequestRef
  let content: RequestContent

  var body: some View {
    switch content {
    case .questions(let questions):
      QuestionsFooter(request: request, questions: questions.items, choices: questions.choices)
    case .permission, .plan:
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

private struct OutageFooter: View {
  @Environment(\.outage) private var outage

  var body: some View {
    if outage != nil { ScreenFooter {} }
  }
}

private struct StateFooter: View {
  var kind: StatusGlyph.Kind?
  let text: String
  var dismissing: StartRef?

  var body: some View {
    ScreenFooter {
      if let dismissing { OperationFailureLine(operation: .dismiss(dismissing)) }
      HStack(spacing: 10) {
        if let kind { StatusGlyph(kind: kind, size: 16) }
        Text(text)
          .textStyle(15, line: 23)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(minHeight: 28)
      .accessibilityElement(children: .combine)
      if let dismissing {
        DismissButton(title: "案内を閉じる", start: dismissing)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.bottom, -10)
      }
    }
  }
}
