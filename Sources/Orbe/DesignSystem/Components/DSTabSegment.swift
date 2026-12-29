import SwiftUI

enum DSTabSegmentMetrics {
  static let frameOutset: CGFloat = Theme.Stroke.hairline
}

struct DSTabSegment<Content: View>: View {
  enum Kind: Equatable {
    case single
    case group(colorIndex: Int)
  }

  var kind: Kind = .single
  @ViewBuilder let content: () -> Content

  private var radius: CGFloat {
    switch kind {
    case .single: Theme.Radius.xs
    case .group: Theme.Radius.sm
    }
  }

  var body: some View {
    HStack(spacing: 0) { content() }
      .frame(maxHeight: .infinity)
      .background {
        switch kind {
        case .single:
          RoundedRectangle(cornerRadius: radius).fill(Color.theme.tabSegBg)
        case .group(let i):
          RoundedRectangle(cornerRadius: radius).fill(Color.theme.tabGroupBg)
          RoundedRectangle(cornerRadius: radius).fill(Color.theme.worktreeTint[i])
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: radius))
      .overlay {
        if case .group(let i) = kind {
          RoundedRectangle(cornerRadius: radius)
            .inset(by: -DSTabSegmentMetrics.frameOutset)
            .strokeBorder(
              Color.theme.worktreeFrame[i], lineWidth: DSTabSegmentMetrics.frameOutset)
        }
      }
  }
}

struct DSSegmentBar: View {
  static let width: CGFloat = 3
  let colorIndex: Int

  var body: some View {
    Rectangle()
      .fill(Color.theme.worktreeBar[colorIndex])
      .frame(width: Self.width)
      .frame(maxHeight: .infinity)
      .contentShape(Rectangle())
  }
}

struct DSSegmentPlus: View {
  static let width: CGFloat = Chrome.tabHeight
  let open: Bool
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    let lit = hovering || open
    HStack(spacing: 0) {
      Rectangle()
        .fill(Color.theme.tabDivider)
        .frame(width: Theme.Stroke.hairline)
      MarkGlyph(
        kind: .plus, width: 10, color: lit ? Color.theme.textPrimary : Color.theme.textMuted
      )
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .frame(width: Self.width)
    .frame(maxHeight: .infinity)
    .background(lit ? Color.theme.surfaceInk.opacity(0.08) : Color.clear)
    .contentShape(Rectangle())
    .onTapGesture(perform: action)
    .onHover { hovering = $0 }
  }
}

#Preview("DSTabSegment") {
  HStack(spacing: Chrome.tabGap) {
    DSTabSegment(kind: .group(colorIndex: WorktreeColor.index(forKey: "orbe"))) {
      DSSegmentBar(colorIndex: WorktreeColor.index(forKey: "orbe"))
      DSTab(title: "src/renderer", active: true, stateGlyph: .working, divided: true)
      DSTab(title: "libghostty", stateGlyph: .waiting, divided: true)
      DSTab(title: "tests", divided: true)
      DSSegmentPlus(open: false, action: {})
    }
    DSTabSegment { DSTab(title: "docs/spec", stateGlyph: .done) }
  }
  .tabRowShell()
  .padding(Theme.Space.phrase)
  .background(Color.theme.bgBase)
}
