import SwiftUI

struct EditorSideRoot: View {
  let shell: EditorShellModel
  let tree: FileTree
  let search: ProjectSearch
  let searchResults: RowList<SearchResultsSource>
  let scm: ScmPanel
  let scmList: RowList<ScmListSource>
  let scmGraphList: RowList<CommitListSource>
  let pullRequest: PrPanel
  let pullRequestList: RowList<PrListSource>
  let pullRequestCommitList: RowList<CommitListSource>
  let sidebar: EditorSidebarState
  let localization: LocalizationStore
  let fontResolver: ChromeFontResolver

  static let space = "editorSide"

  var body: some View {
    GeometryReader { _ in
      if sidebar.isOpen {
        switch shell.panel {
        case .files: ExplorerView(shell: shell, tree: tree)
        case .search: SearchPanelView(search: search, results: searchResults)
        case .sourceControl:
          ScmPanelView(
            panel: scm, list: scmList, graphList: scmGraphList, focusBody: shell.focusBody)
        case .pullRequest:
          PrPanelView(
            panel: pullRequest, list: pullRequestList, commitList: pullRequestCommitList,
            focusBody: shell.focusBody)
        }
      }
    }
    .clipped()
    .coordinateSpace(.named(Self.space))
    .environment(\.localization, localization)
    .environment(\.chromeFontResolver, fontResolver)
  }
}

struct EditorSidebarPanel<Content: View>: View {
  @ViewBuilder let content: Content
  @Environment(\.colorScheme) private var scheme

  private var hairlineAlpha: Double { 0.07 }

  var body: some View {
    let ink = EditorInk(scheme)
    HStack(spacing: 0) {
      VStack(spacing: 0) { content }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      Rectangle().fill(ink.hairline(hairlineAlpha)).frame(width: Theme.Stroke.hairline)
    }
    .frame(maxHeight: .infinity)
    .background(Color.theme.editorSidebarGround)
  }
}

struct EditorSidebarTabs<Tab: Hashable, Trailing: View>: View {
  struct Item {
    let tab: Tab
    let title: String
    let count: Int?
  }

  let items: [Item]
  let selected: Tab
  let select: (Tab) -> Void
  @ViewBuilder let trailing: Trailing

  var body: some View {
    HStack(spacing: Theme.Layout.editorSidebarTabGap) {
      ForEach(items, id: \.tab) { item in
        EditorSidebarTab(title: item.title, count: item.count, isOn: item.tab == selected) {
          select(item.tab)
        }
      }
      Spacer(minLength: 0)
      trailing
        .fixedSize()
        .layoutPriority(1)
    }
    .padding(.top, Theme.Layout.editorSidebarTabsTop)
    .padding(.horizontal, Theme.Layout.editorSidebarTabsPadX)
    .padding(.bottom, Theme.Layout.editorSidebarTabsBottom)
  }
}

private struct EditorSidebarTab: View {
  let title: String
  let count: Int?
  let isOn: Bool
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    HStack(spacing: 6) {
      Text(title)
        .font(Font.theme.editorSidebarTab)
        .truncationMode(.tail)
      if let count {
        Text(count.formatted())
          .font(Font.theme.editorSidebarTabCount)
          .fixedSize()
          .layoutPriority(1)
      }
    }
    .lineLimit(1)
    .foregroundStyle(
      isOn
        ? Color.theme.textPrimary : hovering ? Color.theme.textSecondary : Color.theme.editorMuted
    )
    .padding(.horizontal, Theme.Layout.editorSidebarTabPadX)
    .frame(height: Theme.Layout.editorSidebarTab)
    .background(
      RoundedRectangle(cornerRadius: Theme.Layout.editorSidebarTabRadius)
        .fill(isOn ? Color.theme.editorListSelection : .clear)
    )
    .contentShape(Rectangle())
    .onHover { hovering = $0 }
    .onTapGesture(perform: action)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
  }
}

struct EditorIconButton: View {
  let glyph: EditorGlyphs.Glyph
  let help: String
  let action: () -> Void
  @State private var hovering = false
  @Environment(\.colorScheme) private var scheme

  private static let hoverFillAlpha = 0.08
  private let size: CGFloat = 22
  private let glyphSize: CGFloat = 15

  var body: some View {
    EditorGlyphView(
      glyph: glyph, size: glyphSize,
      color: hovering ? Color.theme.editorText : Color.theme.editorMuted
    )
    .frame(width: size, height: size)
    .background(
      RoundedRectangle(cornerRadius: Theme.Radius.sm)
        .fill(hovering ? EditorInk(scheme).fill(Self.hoverFillAlpha) : .clear)
    )
    .contentShape(Rectangle())
    .onHover { hovering = $0 }
    .onTapGesture(perform: action)
    .help(help)
  }
}

struct TreeChevron: View {
  let open: Bool
  let size: CGFloat
  let color: Color

  var body: some View {
    EditorGlyphView(glyph: EditorGlyphs.chevron, size: size, color: color)
      .rotationEffect(open ? .degrees(90) : .zero)
      .frame(width: size)
  }
}
