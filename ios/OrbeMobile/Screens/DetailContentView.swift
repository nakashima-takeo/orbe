import SwiftUI

struct DetailContentView: View {
  let content: Detail.Content
  let footer: Detail.Footer?

  var body: some View {
    switch content {
    case .conversation(let conversation, let heading):
      ScreenBody(top: 12, side: 18, bottom: 20) {
        ConversationView(conversation: conversation, heading: heading)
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
    case .reply(let tab): ReplyFooter(tab: tab)
    case .working: StateFooter(kind: .working, text: "実行中")
    case .answerOnMac(let text): StateFooter(kind: .waiting, text: text)
    case nil: EmptyView()
    }
  }
}

private struct ConversationView: View {
  let conversation: Conversation
  let heading: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      if let heading {
        Text(heading)
          .textStyle(16, line: 25, weight: .semibold)
          .accessibilityAddTraits(.isHeader)
          .padding(.horizontal, 4)
      }
      if let prompt = conversation.prompt {
        HStack(alignment: .top, spacing: 9) {
          Icon(.prompt, size: 13, color: Palette.accent).padding(.top, 5)
          Text(prompt)
            .textStyle(15, line: 23, weight: .medium)
            .foregroundStyle(Palette.textPrompt)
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
      if let response = conversation.response {
        MarkdownView(source: response, style: .response).padding(.horizontal, 4)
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

  @Environment(AppState.self) private var state
  @State private var hasFailed = false

  var body: some View {
    VStack(spacing: 0) {
      if hasFailed { FailureLine(text: "指示を送信できませんでした。通信状況を確認してください。") }
      Composer(placeholder: "続けて指示を入力…") { hasFailed = !state.instruct(tab, $0) }
    }
    .padding(.horizontal, 14)
  }
}

private struct StateFooter: View {
  let kind: StatusGlyph.Kind
  let text: String

  var body: some View {
    ScreenFooter {
      HStack(spacing: 10) {
        StatusGlyph(kind: kind, size: 16)
        Text(text)
          .textStyle(15, line: 23)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(minHeight: 28)
      .accessibilityElement(children: .combine)
    }
  }
}
