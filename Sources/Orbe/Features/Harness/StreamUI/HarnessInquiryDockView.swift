import SwiftUI

struct HarnessInquiryDockView: View {
  let model: HarnessInquiryDockModel
  let stream: HarnessStreamModel

  @Environment(\.localization) private var localization
  @State private var hoveredTabIndex: Int?
  @State private var isSourceHovered = false
  @State private var isMoreHovered = false

  var body: some View {
    if case .stream = stream.screenMode, stream.isLive, let inquiry = model.activeInquiry {
      dockCard(for: inquiry)
        .onChange(of: stream.inquiryFocusRequest, initial: true) { _, _ in
          stream.handleDockFocusViewAttached()
        }
    }
  }

  private func dockCard(for inquiry: HarnessInquiry) -> some View {
    HarnessDockCard(
      stream: stream,
      isBottomRounded: !stream.showsComposerInput && !stream.showsQueuedInputs
    ) {
      topRow(for: inquiry)
      switch inquiry.kind {
      case .question(let questions):
        HarnessInquiryQuestionView(
          inquiryId: inquiry.id,
          questions: questions,
          model: model,
          stream: stream
        )
        .id(inquiry.id)
      case .permission(let permission):
        HarnessInquiryPermissionView(
          inquiryId: inquiry.id,
          permission: permission,
          model: model,
          stream: stream
        )
        .id(inquiry.id)
      }
      if let error = model.errorMessage, !error.isEmpty {
        HarnessDockErrorRow(message: error)
      }
    }
  }

  private func topRow(for inquiry: HarnessInquiry) -> some View {
    HStack(spacing: Theme.Space.step) {
      leadingHeader(for: inquiry)
      Spacer(minLength: Theme.Space.step)
      topMeta(for: inquiry)
    }
  }

  @ViewBuilder
  private func leadingHeader(for inquiry: HarnessInquiry) -> some View {
    switch inquiry.kind {
    case .question(let questions) where questions.count > 1:
      questionTabsLeading(inquiryId: inquiry.id, questions: questions)
    case .question(let questions):
      HarnessDockHeading(title: singleQuestionTitle(inquiryId: inquiry.id, questions: questions))
    case .permission(let permission):
      HarnessDockHeading(
        title: localization.string(HarnessPermissionPresentation.headingKey(for: permission))
      )
    }
  }

  private func questionTabsLeading(inquiryId: String, questions: [HarnessUserQuestion]) -> some View
  {
    let draft = model.questionDraft(for: inquiryId, count: questions.count)
    let tabs = questions.enumerated().map { index, question in
      let answered = model.isQuestionAnswered(at: index, in: inquiryId, questions: questions)
      return (index: index, question: question, answered: answered)
    }
    return HStack(spacing: Theme.Space.beat) {
      StatusGlyphView(kind: .waiting, size: Theme.Layout.harnessInquiryHeaderGlyphSize)
      ScrollViewReader { proxy in
        ScrollView(.horizontal) {
          HStack(spacing: Theme.Space.beat) {
            ForEach(tabs, id: \.index) { tab in
              questionTabButton(
                index: tab.index,
                question: tab.question,
                answered: tab.answered,
                isCurrent: tab.index == draft.currentQuestionIndex
              )
              .id(tab.index)
            }
          }
        }
        .scrollIndicators(.never)
        .onChange(of: draft.currentQuestionIndex, initial: true) { _, target in
          proxy.scrollTo(target)
        }
        .onChange(of: inquiryId) { _, newId in
          let current = model.questionDraft(for: newId, count: questions.count).currentQuestionIndex
          proxy.scrollTo(current)
        }
      }
    }
    .frame(minWidth: 0, alignment: .leading)
  }

  private func questionTabButton(
    index: Int,
    question: HarnessUserQuestion,
    answered: Bool,
    isCurrent: Bool
  ) -> some View {
    let header = HarnessTextSanitizer.sanitizeTitle(question.header)
    let title = header.isEmpty ? "\(index + 1)" : header
    let isHovered = hoveredTabIndex == index
    let foreground: Color =
      isCurrent
      ? Color.theme.textPrimary
      : (isHovered ? Color.theme.textSecondary : Color.theme.textMuted)
    return Button {
      model.selectQuestionTab(index)
    } label: {
      HStack(spacing: Theme.Space.tick) {
        Text(verbatim: title)
          .font(Font.theme.harnessInquirySource.weight(isCurrent ? .semibold : .regular))
          .foregroundStyle(foreground)
          .lineLimit(1)
        if answered, !isCurrent {
          MarkGlyph(
            kind: .success,
            width: Theme.Layout.harnessInquirySmallGlyphSize,
            color: Color.theme.success
          )
        }
      }
      .padding(.top, 1)
      .padding(.bottom, Theme.Space.tick)
      .overlay(alignment: .bottom) {
        if isCurrent {
          Capsule()
            .fill(Color.theme.accentBright)
            .frame(height: Theme.Layout.harnessInquiryTabUnderlineHeight)
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover {
      hoveredTabIndex = $0 ? index : (hoveredTabIndex == index ? nil : hoveredTabIndex)
    }
  }

  @ViewBuilder
  private func topMeta(for inquiry: HarnessInquiry) -> some View {
    let showsSource = inquiry.sessionId != stream.activeDisplayedSessionId
    let extraCount = max(0, model.inquiries.count - 1)
    if showsSource {
      sourceLinkButton(sessionId: inquiry.sessionId)
    }
    if extraCount > 0 {
      moreInquiriesButton(extraCount: extraCount)
        .fixedSize()
        .layoutPriority(2)
    }
  }

  private func sourceLinkButton(sessionId: String) -> some View {
    let name = sourceName(for: sessionId)
    let color = isSourceHovered ? Color.theme.textPrimary : Color.theme.textMuted
    return Button {
      model.openSourceSession(sessionId)
    } label: {
      HStack(spacing: 3) {
        Text(verbatim: name)
          .font(Font.theme.harnessInquiryMeta)
          .lineLimit(1)
          .truncationMode(.tail)
        MarkGlyph(
          kind: .chevronRight,
          width: Theme.Layout.harnessInquirySmallGlyphSize,
          color: color
        )
        .fixedSize()
      }
      .foregroundStyle(color)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(localization.format(.harnessInquiryOpenSourceHelp, name))
    .onHover { isSourceHovered = $0 }
  }

  private func moreInquiriesButton(extraCount: Int) -> some View {
    let label = localization.format(.harnessInquiryMoreCount, extraCount)
    let color = isMoreHovered ? Color.theme.textPrimary : Color.theme.textMuted
    return Button {
      model.cycleInquiry(delta: 1)
      stream.focusInquiryDock()
    } label: {
      HStack(spacing: 3) {
        Text(verbatim: label)
          .font(Font.theme.harnessInquiryMeta)
          .lineLimit(1)
        MarkGlyph(
          kind: .chevronRight,
          width: Theme.Layout.harnessInquirySmallGlyphSize,
          color: color
        )
      }
      .foregroundStyle(color)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(label)
    .onHover { isMoreHovered = $0 }
  }

  private func singleQuestionTitle(inquiryId: String, questions: [HarnessUserQuestion]) -> String {
    let draft = model.questionDraft(for: inquiryId, count: questions.count)
    if questions.indices.contains(draft.currentQuestionIndex) {
      let header = HarnessTextSanitizer.sanitizeTitle(
        questions[draft.currentQuestionIndex].header)
      if !header.isEmpty { return header }
    }
    return localization.string(.harnessInquiryDefaultTitle)
  }

  private func sourceName(for sessionId: String) -> String {
    let session = stream.sessions.first { $0.id == sessionId }
    return HarnessSessionPresentation.shortName(
      id: sessionId,
      isRoot: session.map { $0.parentId == nil } ?? (sessionId == stream.rootSessionId),
      agent: session?.agent,
      localization: localization
    )
  }
}
