import SwiftUI

private struct ElapsedSince: View {
  let date: Date

  var body: some View {
    VisibleTimelineView(.periodic(from: .now, by: 1)) { now in
      Text(AttentionSnapshot.elapsedLabel(from: date, to: now))
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)
    }
  }
}

struct ClosedAgentRowView: View {
  let row: ClosedAgentRow
  let match: ClosedAgentMatch?

  @Environment(\.paletteRowSelected) private var isSelected

  private var item: ClosedAgentItem { row.item }

  private var showsMatchedMessage: Bool {
    guard let match, let message = row.message else { return false }
    return match.matches(message)
  }

  var body: some View {
    HStack(alignment: .top, spacing: Theme.Layout.closedAgentsRowGap) {
      badge
      VStack(alignment: .leading, spacing: Theme.Space.tick) {
        ClosedAgentMatchedLine(
          text: item.heading, match: match, font: Theme.Typography.workspaceName
        )
        .foregroundStyle(Color.theme.textPrimary)
        HStack(spacing: Theme.Space.step) {
          if let folder = item.folderName {
            folderLabel(folder).layoutPriority(showsMatchedMessage ? 0 : 1)
          }
          if let message = row.message {
            ClosedAgentMatchedLine(
              text: message, match: match, font: Theme.Typography.closedAgentsMessage
            )
            .foregroundStyle(Color.theme.textMuted)
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.trailing, Theme.Layout.closedAgentsRowGap)
      VStack(alignment: .trailing, spacing: Theme.Space.tick) {
        ElapsedSince(date: item.closedAt).padding(.top, Theme.Stroke.hairline)
        if let count = item.sentMessages?.count { countLabel(count) }
      }
      .fixedSize()
    }
    .padding(.vertical, Theme.Space.hair)
  }

  private var badge: some View {
    ClosedAgentMatchedText(
      text: item.cliName, match: match, font: Theme.Typography.closedAgentsBadge
    )
    .foregroundStyle(isSelected ? Color.theme.textPrimary : Color.theme.textSecondary)
    .lineLimit(1)
    .frame(
      width: Theme.Layout.closedAgentsBadgeWidth, height: Theme.Layout.closedAgentsBadgeHeight
    )
    .background(
      RoundedRectangle(cornerRadius: Theme.Layout.closedAgentsBadgeRadius)
        .fill(Color.theme.plainPillFill))
  }

  private func folderLabel(_ name: String) -> some View {
    HStack(spacing: Theme.Space.tick) {
      MarkGlyph(
        kind: .folderWithFlap, width: Theme.Layout.closedAgentsRowFolderGlyph,
        color: Color.theme.textSecondary)
      ClosedAgentMatchedLine(text: name, match: match, font: Theme.Typography.paneRow)
        .foregroundStyle(Color.theme.textSecondary)
    }
  }

  private func countLabel(_ count: Int) -> some View {
    HStack(spacing: Theme.Layout.closedAgentsRowCountGap) {
      MarkGlyph(
        kind: .bubble, width: Theme.Layout.closedAgentsRowBubbleGlyph,
        color: Color.theme.textMuted)
      Text("\(count)")
        .font(Font.theme.meta)
        .foregroundStyle(Color.theme.textMuted)
    }
  }
}
