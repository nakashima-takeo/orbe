import SwiftUI

struct ClosedAgentDetailView: View {
  let item: ClosedAgentItem?
  let match: ClosedAgentMatch?

  private enum ShownMessages: Hashable {
    case firstAndLast(lineLimit: Int)
    case last(lineLimit: Int)

    static let fromMostToLeast: [Self] = {
      let lineLimits = [5, 4, 3, 2, 1]
      return lineLimits.map(Self.firstAndLast) + lineLimits.map(Self.last)
    }()
  }

  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    GeometryReader { geo in
      if let item {
        let messageWidth = geo.size.width - Theme.Space.span * 2
        ViewThatFits(in: .vertical) {
          if let messages = item.sentMessages {
            ForEach(ShownMessages.fromMostToLeast, id: \.self) { shown in
              detail(item) {
                switch shown {
                case .firstAndLast(let lineLimit):
                  conversation(messages, lineLimit: lineLimit, width: messageWidth)
                case .last(let lineLimit):
                  datedBubble(messages.last, lineLimit: lineLimit, width: messageWidth)
                }
              }
            }
          }
          detail(item) { EmptyView() }
          Color.clear
        }
        .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
      }
    }
    .background(Color.theme.railFill)
    .clipped()
  }

  private func detail(
    _ item: ClosedAgentItem, @ViewBuilder messages: () -> some View
  ) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      header(item)
      messages().padding(.top, Theme.Space.span)
    }
    .padding(Theme.Space.span)
  }

  private func header(_ item: ClosedAgentItem) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      fontResolver.text(item.heading, base: Theme.Typography.title)
        .font(Font.theme.title)
        .foregroundStyle(Color.theme.textPrimary)
        .lineLimit(2)
        .lineSpacing(Theme.Layout.closedAgentsDetailTitleSpacing)
        .fixedSize(horizontal: false, vertical: true)
      HStack(spacing: Theme.Layout.closedAgentsDetailGap) {
        Text(verbatim: item.cliName)
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textSecondary)
          .lineLimit(1)
          .fixedSize()
          .padding(.horizontal, Theme.Layout.closedAgentsDetailBadgePadX)
          .padding(.vertical, Theme.Space.hair)
          .background(
            RoundedRectangle(cornerRadius: Theme.Layout.closedAgentsBadgeRadius)
              .fill(Color.theme.plainPillFill))
        if let path = item.folderPath {
          HStack(spacing: Theme.Layout.closedAgentsDetailFolderGap) {
            MarkGlyph(
              kind: .folderWithFlap, width: Theme.Layout.closedAgentsDetailFolderGlyph,
              color: Color.theme.textSecondary)
            fontResolver.text(path, base: Theme.Typography.chrome)
              .font(Font.theme.chrome)
              .foregroundStyle(Color.theme.textSecondary)
              .lineLimit(1)
              .truncationMode(.middle)
          }
        }
      }
      .padding(.top, Theme.Layout.closedAgentsDetailMetaTop)
    }
  }

  private func conversation(
    _ messages: SentMessages, lineLimit: Int, width: CGFloat
  ) -> some View {
    VStack(spacing: Theme.Layout.closedAgentsDetailGap) {
      datedBubble(messages.first, lineLimit: lineLimit, width: width)
      if messages.count > 2 { omission }
      if messages.count > 1 {
        if Calendar.current.isDate(messages.last.sentAt, inSameDayAs: messages.first.sentAt) {
          bubble(messages.last, lineLimit: lineLimit, width: width)
        } else {
          datedBubble(messages.last, lineLimit: lineLimit, width: width)
        }
      }
    }
  }

  private func datedBubble(
    _ message: SentMessages.Message, lineLimit: Int, width: CGFloat
  ) -> some View {
    VStack(spacing: Theme.Layout.closedAgentsDetailGap) {
      DayBadge(date: message.sentAt)
      bubble(message, lineLimit: lineLimit, width: width)
    }
  }

  private func bubble(
    _ message: SentMessages.Message, lineLimit: Int, width: CGFloat
  ) -> some View {
    SentMessageBubble(message: message, match: match, lineLimit: lineLimit, width: width)
  }

  private var omission: some View {
    VStack(spacing: Theme.Space.tick) {
      ForEach(0..<3, id: \.self) { _ in
        Circle()
          .fill(Color(nsColor: Theme.Color.closedAgentsDots))
          .frame(width: Theme.Layout.closedAgentsDot, height: Theme.Layout.closedAgentsDot)
      }
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, Theme.Space.tick)
  }
}

private struct DayBadge: View {
  let date: Date

  private static let formatter = fixedDateFormatter("MM/dd")

  var body: some View {
    Text(Self.formatter.string(from: date))
      .font(Font.theme.meta)
      .foregroundStyle(Color.theme.textSecondary)
      .padding(.horizontal, Theme.Layout.closedAgentsDayPadX)
      .padding(.vertical, Theme.Layout.closedAgentsDayPadY)
      .background(Capsule().fill(Color.theme.plainPillFill))
      .frame(maxWidth: .infinity)
  }
}

private struct SentMessageBubble: View {
  let message: SentMessages.Message
  let match: ClosedAgentMatch?
  let lineLimit: Int
  let width: CGFloat

  private static let formatter = fixedDateFormatter("HH:mm")
  private static let font = Theme.Typography.body

  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    let time = Self.formatter.string(from: message.sentAt)
    HStack(alignment: .bottom, spacing: Theme.Layout.closedAgentsBubbleTimeGap) {
      Spacer(minLength: 0)
      Text(time)
        .font(Font.theme.sectionLabel)
        .foregroundStyle(Color.theme.textMuted)
        .padding(.bottom, Theme.Space.hair)
        .fixedSize()
      ClosedAgentMatchedText(text: shownText(beside: time), match: match, font: Self.font)
        .lineSpacing(Theme.Layout.closedAgentsBubbleLineSpacing)
        .foregroundStyle(Color.theme.textPrimary)
        .lineLimit(lineLimit)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, Theme.Layout.closedAgentsBubblePadX)
        .padding(.vertical, Theme.Layout.closedAgentsBubblePadY)
        .background(
          RoundedRectangle(cornerRadius: Theme.Layout.closedAgentsBubbleRadius)
            .fill(Color(nsColor: Theme.Color.closedAgentsBubble))
        )
        .layoutPriority(1)
    }
  }

  private func shownText(beside time: String) -> String {
    guard let match, let hit = match.firstRange(in: message.text) else { return message.text }
    let textWidth =
      width - Theme.Layout.closedAgentsBubblePadX * 2 - Theme.Layout.closedAgentsBubbleTimeGap * 2
      - fontResolver.width(time, base: Theme.Typography.sectionLabel)
    return ClosedAgentBubbleFit.shows(
      hit, of: message.text, lineLimit: lineLimit, width: textWidth, font: Self.font)
      ? message.text : match.excerpt(of: message.text)
  }
}

enum ClosedAgentBubbleFit {
  static func shows(
    _ hit: Range<String.Index>, of text: String, lineLimit: Int, width: CGFloat, font: NSFont
  ) -> Bool {
    let attributed = NSAttributedString(string: text, attributes: [.font: font])
    let typesetter = CTTypesetterCreateWithAttributedString(attributed)
    let hitEnd = NSRange(text.startIndex..<hit.upperBound, in: text).length
    var cursor = 0
    for line in 1...lineLimit {
      cursor += CTTypesetterSuggestLineBreak(typesetter, cursor, width)
      if cursor >= attributed.length { return true }
      if line < lineLimit, cursor >= hitEnd { return true }
    }
    return false
  }
}

private func fixedDateFormatter(_ format: String) -> DateFormatter {
  let formatter = DateFormatter()
  formatter.locale = Locale(identifier: "en_US_POSIX")
  formatter.dateFormat = format
  return formatter
}
