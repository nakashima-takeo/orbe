import SwiftUI

struct DetailContentView: View {
  let content: Detail.Content
  let footer: Detail.Footer?

  var body: some View {
    switch content {
    case .loading:
      ScreenBody(top: 12, side: 22, bottom: 20) { ProgressLine(text: "読み込み中") }
    case .message(let text, let heading):
      ScreenBody(top: 12, side: 22, bottom: 20) {
        VStack(alignment: .leading, spacing: 10) {
          if let heading {
            Text(heading)
              .textStyle(14, line: 21, weight: .medium)
              .foregroundStyle(Palette.textMuted)
              .accessibilityAddTraits(.isHeader)
          }
          Text(text).textStyle(15, line: 23).foregroundStyle(Palette.textSecondary)
        }
      }
    case .conversation(let conversation, let heading, let folder):
      ScreenBody(top: 12, side: 18, bottom: 20) {
        ConversationView(conversation: conversation, heading: heading, folder: folder)
      }
    case .screen(let text):
      ScreenBody(top: 12, side: 18, bottom: 24) { TerminalText(text: text) }
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        // 開始位置は、見出しと下端の大きさが決まる前に計算される。
        .defaultScrollAnchor(.bottom, for: .sizeChanges)
    case .permission(let permission):
      ScreenBody(top: 14, side: 20, bottom: 20) { PermissionView(permission: permission) }
    }
    switch footer {
    case .reply(let tab, let note): ReplyFooter(tab: tab, note: note)
    case .working: StateFooter(kind: .working, text: "実行中")
    case .answerOnMac(let text): StateFooter(kind: .waiting, text: text)
    case .status(let text): StateFooter(text: text)
    case nil: OutageFooter()
    }
  }
}

private struct ConversationView: View {
  let conversation: Conversation
  let heading: String?
  let folder: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      if let heading {
        Text(heading)
          .textStyle(16, line: 25, weight: .semibold)
          .accessibilityAddTraits(.isHeader)
          .padding(.horizontal, 4)
      }
      if let folder { FolderLine(folder: folder).padding(.horizontal, 4) }
      if let prompt = conversation.prompt {
        HStack(alignment: .top, spacing: 9) {
          Icon(.prompt, size: 13, color: Palette.accent).padding(.top, 5)
          VStack(alignment: .leading, spacing: 8) {
            Text(prompt.text)
              .textStyle(15, line: 23, weight: .medium)
              .foregroundStyle(Palette.textPrompt)
            if prompt.isTruncated { OmissionLine() }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 13)
        .padding(.horizontal, 15)
        .background(Palette.accent.opacity(0.1), in: .rect(cornerRadius: 13, style: .circular))
        .overlay {
          RoundedRectangle(cornerRadius: 13, style: .circular)
            .strokeBorder(Palette.accentBright.opacity(0.2), lineWidth: 1)
        }
      }
      if let message = conversation.message {
        Text(message).textStyle(15, line: 23).padding(.horizontal, 4)
      }
      if let response = conversation.response {
        VStack(alignment: .leading, spacing: 10) {
          if !response.answersPrompt {
            Text("前の指示への応答")
              .textStyle(14, line: 21, weight: .medium)
              .foregroundStyle(Palette.textMuted)
          }
          MarkdownView(source: response.text.text, style: .response)
          if response.text.isTruncated { OmissionLine() }
        }
        .padding(.horizontal, 4)
      }
    }
  }
}

private struct TerminalText: View {
  let text: String

  var body: some View {
    Text(coloredText).textStyle(13, line: 21, isMono: true)
  }

  private var coloredText: AttributedString {
    text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
      .reduce(into: AttributedString()) { result, line in
        var row = AttributedString((line.offset == 0 ? "" : "\n") + line.element)
        if ["❯ ", "› ", "> "].contains(where: line.element.hasPrefix) {
          row.foregroundColor = Palette.accentBright
        }
        result += row
      }
  }
}

private struct ReplyFooter: View {
  let tab: TabRef
  let note: String?

  @Environment(AppState.self) private var state

  var body: some View {
    VStack(spacing: 0) {
      OutageNote()
      if let note {
        Text(note)
          .textStyle(14, line: 21)
          .foregroundStyle(Palette.textSecondary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 4)
          .padding(.bottom, 10)
      }
      OperationFailureLine(operation: .instruct(tab))
      Composer(
        placeholder: "続けて指示を入力…", text: Bindable(state)[instruction: tab].text,
        isSending: state.isSending(.instruct(tab))
      ) {
        await state.instruct(tab)
      }
    }
    .padding(.horizontal, 14)
  }
}

private struct OutageFooter: View {
  @Environment(\.outage) private var outage

  var body: some View {
    if outage != nil { ScreenFooter {} }
  }
}

struct StateFooter: View {
  var kind: StatusGlyph.Kind?
  let text: String

  var body: some View {
    ScreenFooter {
      HStack(spacing: 10) {
        if let kind { StatusGlyph(kind: kind, size: 16) }
        Text(text)
          .textStyle(15, line: 23)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(minHeight: 28)
      .accessibilityElement(children: .combine)
    }
  }
}
