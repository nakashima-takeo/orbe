import SwiftUI

struct DetailContentView: View {
  let content: Detail.Content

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
      let exchange = Detail.Exchange(conversation, heading: heading)
      let showsPromptAtBottom = heading == nil && conversation.isPromptSentHere
      let anchor: UnitPoint? = showsPromptAtBottom ? .bottom : nil
      ScreenBody(
        top: 12, side: 18, bottom: showsPromptAtBottom ? .noticeAreaHeight : 20, subject: exchange
      ) {
        ConversationView(exchange: exchange, message: conversation.message, folder: folder)
      }
      .defaultScrollAnchor(anchor, for: .initialOffset)
      .defaultScrollAnchor(anchor, for: .sizeChanges)
    case .screen(let text):
      ScreenBody(top: 12, side: 18, bottom: 24) { TerminalText(text: text) }
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        // 開始位置は、見出しと下端の大きさが決まる前に計算される。
        .defaultScrollAnchor(.bottom, for: .sizeChanges)
    case .permission(let permission):
      ScreenBody(top: 14, side: 20, bottom: 20) { PermissionView(permission: permission) }
    }
  }
}

private struct ConversationView: View {
  let exchange: Detail.Exchange
  let message: String?
  let folder: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      if let heading = exchange.heading {
        Text(heading)
          .textStyle(16, line: 25, weight: .semibold)
          .accessibilityAddTraits(.isHeader)
          .padding(.horizontal, 4)
      }
      if let folder { FolderLine(folder: folder).padding(.horizontal, 4) }
      if exchange.showsResponseFirst { response }
      if let prompt = exchange.prompt { PromptBubble(prompt: prompt) }
      if let message {
        Text(message).textStyle(15, line: 23).padding(.horizontal, 4)
      }
      if !exchange.showsResponseFirst { response }
    }
  }

  @ViewBuilder private var response: some View {
    if let response = exchange.response {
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

private struct PromptBubble: View {
  let prompt: Excerpt

  var body: some View {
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
