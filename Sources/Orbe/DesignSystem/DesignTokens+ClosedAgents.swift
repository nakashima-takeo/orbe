import AppKit

extension Theme.Typography {
  static let closedAgentsBadge = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium)
  static let closedAgentsMessage = NSFont.systemFont(ofSize: 11, weight: .regular)
}

extension Theme.Color {
  static let closedAgentsBubble = editorPerAppearance(
    light: accentPrimary.withAlphaComponent(0.16), dark: accentPrimary.withAlphaComponent(0.30))
  static let closedAgentsDots = borderInk.withAlphaComponent(0.45)
}

extension Theme.Layout {
  static let closedAgentsBadgeWidth: CGFloat = 50
  static let closedAgentsBadgeHeight: CGFloat = 18
  static let closedAgentsBadgeRadius: CGFloat = 5
  static let closedAgentsRowGap: CGFloat = 10
  static let closedAgentsRowFolderGlyph: CGFloat = 12
  static let closedAgentsRowBubbleGlyph: CGFloat = 11.5
  static let closedAgentsRowCountGap: CGFloat = 3
  static let closedAgentsDetailGap: CGFloat = 10
  static let closedAgentsDetailTitleSpacing: CGFloat = 3
  static let closedAgentsDetailMetaTop: CGFloat = 9
  static let closedAgentsDetailBadgePadX: CGFloat = 7
  static let closedAgentsDetailFolderGlyph: CGFloat = 13.5
  static let closedAgentsDetailFolderGap: CGFloat = 5
  static let closedAgentsDayPadX: CGFloat = 9
  static let closedAgentsDayPadY: CGFloat = 3
  static let closedAgentsBubbleRadius: CGFloat = 13
  static let closedAgentsBubblePadX: CGFloat = 12
  static let closedAgentsBubblePadY: CGFloat = 8
  static let closedAgentsBubbleLineSpacing: CGFloat = 3.5
  static let closedAgentsBubbleTimeGap: CGFloat = 7
  static let closedAgentsDot: CGFloat = 3
}
