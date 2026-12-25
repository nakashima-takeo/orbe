import SwiftUI

struct ExplorerView: View {
  let shell: EditorShellModel
  let tree: FileTree
  @State private var pendingFraction: CGFloat?
  @State private var pendingReveal: String?

  init(shell: EditorShellModel, tree: FileTree) {
    self.shell = shell
    self.tree = tree
    let selected = tree.selected
    let reveals = selected != nil && selected != tree.scrolledSelection
    _pendingReveal = State(initialValue: reveals ? tree.selectedRowID : nil)
    _pendingFraction = State(
      initialValue: !reveals && tree.scrollFraction > 0 ? tree.scrollFraction : nil)
  }
  @Environment(\.localization) private var l10n

  private enum Content: Hashable { case tree }

  private static func range(_ geometry: ScrollGeometry) -> CGFloat {
    geometry.contentSize.height - geometry.containerSize.height
  }

  var body: some View {
    EditorSidebarPanel {
      topRow
      ExplorerFilterNotes(filter: tree.filter)
      ScrollViewReader { proxy in
        ScrollView(.vertical) {
          LazyVStack(spacing: 0) {
            ForEach(tree.rows) { row in
              if case .input(let isDirectory, let isExpanded, _, let generation) = row.kind {
                InlineInputRow(
                  row: row, isDirectory: isDirectory, isExpanded: isExpanded,
                  generation: generation, tree: tree, shell: shell)
              } else {
                TreeRowView(row: row, tree: tree, shell: shell)
              }
            }
          }
          .onGeometryChange(for: CGFloat.self) {
            $0.frame(in: .named(EditorSideRoot.space)).minY
          } action: { top in
            shell.updateExplorerLayout { $0.rows.contentTop = top }
          }
          .padding(.horizontal, Theme.Layout.editorTreeInset)
          .padding(.bottom, Theme.Layout.editorRow)
          .sidebarScrollContent(id: Content.tree)
        }
        .scrollIndicators(.never)
        .onGeometryChange(for: CGRect.self) {
          $0.frame(in: .named(EditorSideRoot.space))
        } action: { frame in
          shell.updateExplorerLayout { $0.rows.viewport = frame }
        }
        .onScrollGeometryChange(for: ScrollGeometry.self, of: \.self) { _, geometry in
          let range = Self.range(geometry)
          if let path = pendingReveal {
            pendingReveal = nil
            Task { @MainActor in proxy.scrollTo(path, anchor: .center) }
          }
          if let pending = pendingFraction {
            guard range > 0 else { return }
            pendingFraction = nil
            Task { @MainActor in proxy.scrollTo(Content.tree, anchor: UnitPoint(x: 0, y: pending)) }
            return
          }
          tree.scrollFraction = range > 0 ? min(1, max(0, geometry.contentOffset.y / range)) : 0
          tree.scrolledSelection = tree.selected
        }
        .sidebarScrollbar(proxy, contentID: Content.tree)
        .onChange(of: tree.input?.generation) { _, _ in
          if let input = tree.input { proxy.scrollTo(FileTree.inputRowID(input)) }
        }
        .onChange(of: tree.selected) { _, path in
          if let id = tree.selectedRowID { proxy.scrollTo(id) }
          tree.scrolledSelection = path
        }
        .onChange(of: tree.filter.shown?.text) { _, text in
          guard text != nil else { return }
          Task { @MainActor in proxy.scrollTo(Content.tree, anchor: .top) }
        }
        .onChange(of: tree.filter.isActive) { _, active in
          let row = tree.input.map(FileTree.inputRowID) ?? tree.selectedRowID
          guard !active, let id = row else { return }
          Task { @MainActor in proxy.scrollTo(id, anchor: .center) }
        }
      }
    }
    .onDisappear { tree.explorerFocus = nil }
  }

  private var topRow: some View {
    HStack(spacing: Theme.Space.hair) {
      ExplorerFilterField(tree: tree, shell: shell)
        .padding(.trailing, Theme.Layout.editorTreeFieldGap)
      EditorIconButton(
        glyph: EditorGlyphs.newFile, help: l10n.string(.editorNewFile), action: shell.createFile)
      EditorIconButton(
        glyph: EditorGlyphs.newFolder, help: l10n.string(.editorNewFolder),
        action: shell.createDirectory)
      EditorIconButton(
        glyph: EditorGlyphs.collapseAll, help: l10n.string(.editorCollapseAll),
        action: shell.collapseAll)
    }
    .frame(height: Theme.Layout.editorTreeField)
    .padding(Theme.Layout.editorTreeTopPad)
    .overlay(alignment: .bottom) {
      if tree.filter.isWaiting { EditorProgressLine() }
    }
  }
}

private struct ExplorerFilterField: View {
  let tree: FileTree
  let shell: EditorShellModel
  @Environment(\.localization) private var l10n

  var body: some View {
    EditorFieldFrame(
      height: Theme.Layout.editorTreeField, isFocused: tree.explorerFocus == .filter
    ) {
      EditorTextField(
        text: tree.filter.text, placeholder: l10n.string(.editorFilterPlaceholder),
        font: Theme.Typography.editorTreeFilter, placeholderColor: Theme.Color.editorMuted,
        onTextChange: tree.setFilterText,
        onFocusChange: { focused in
          if focused {
            tree.explorerFocus = .filter
          } else if tree.explorerFocus == .filter {
            tree.explorerFocus = nil
          }
        },
        onEscape: { _ in
          if tree.filter.isActive {
            tree.setFilterText("")
          } else {
            shell.focusBody()
          }
        })
    }
  }
}

private struct ExplorerFilterNotes: View {
  let filter: FileTreeFilter
  @Environment(\.localization) private var l10n

  var body: some View {
    let lines = self.lines
    if !lines.isEmpty {
      VStack(alignment: .leading, spacing: Theme.Space.hair) {
        ForEach(lines, id: \.self) { line in
          Text(l10n.string(line)).fixedSize(horizontal: false, vertical: true)
        }
      }
      .font(Font.theme.editorSearchNote)
      .foregroundStyle(Color.theme.editorTertiary)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, Theme.Space.beat)
      .padding(.bottom, Theme.Space.step)
    }
  }

  private var lines: [L10nKey] {
    guard filter.isActive else { return [] }
    if filter.listFailed { return [.editorFilterListFailed] }
    guard let result = filter.shown else { return [] }
    var lines: [L10nKey] = []
    if result.matchCount == 0 { lines.append(.editorFilterNoMatches) }
    if result.matchesTruncated { lines.append(.editorFilterTooManyMatches) }
    if result.listTruncated { lines.append(.editorFilterTooManyFiles) }
    return lines
  }
}
