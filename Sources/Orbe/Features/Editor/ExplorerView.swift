import SwiftUI

struct ExplorerView: View {
  let shell: EditorShellModel
  let tree: FileTree

  var body: some View {
    ExplorerContentView(shell: shell, tree: tree)
      .id(ObjectIdentifier(tree))
  }
}

private struct ExplorerContentView: View {
  private struct LoadSelectionState: Equatable {
    let hasLoadedEntries: Bool
    let selected: String?
  }

  let shell: EditorShellModel
  let tree: FileTree
  @State private var scroll: ExplorerScrollController
  @Environment(\.localization) private var l10n

  init(shell: EditorShellModel, tree: FileTree) {
    self.shell = shell
    self.tree = tree
    _scroll = State(initialValue: ExplorerScrollController(tree: tree))
  }

  var body: some View {
    let rows = tree.rows
    EditorSidebarPanel {
      topRow
      ExplorerFilterNotes(filter: tree.filter)
      ScrollView(.vertical) {
        LazyVStack(spacing: 0) {
          ForEach(rows) { row in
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
        .background(alignment: .topLeading) {
          ExplorerScrollBridge(controller: scroll)
            .frame(width: 0, height: 0)
        }
        .sidebarScrollContent()
      }
      .scrollIndicators(.never)
      .onScrollPhaseChange { _, newPhase in
        if newPhase == .interacting { scroll.userDidInteract() }
      }
      .onGeometryChange(for: CGRect.self) {
        $0.frame(in: .named(EditorSideRoot.space))
      } action: { frame in
        shell.updateExplorerLayout { $0.rows.viewport = frame }
      }
      .sidebarScrollbar { scroll.scrollTo(offset: $0) }
      .onChange(of: rows.count) { _, _ in
        scroll.scheduleMoveIfNeeded()
      }
      .onChange(of: tree.input?.generation) { _, _ in
        if let input = tree.input {
          scroll.request(.revealRow(id: FileTree.inputRowID(input), centered: false))
        }
      }
      .onChange(
        of: LoadSelectionState(hasLoadedEntries: tree.hasLoadedEntries, selected: tree.selected)
      ) { old, new in
        if new.selected != old.selected {
          scroll.selectionDidChange(wasLoaded: old.hasLoadedEntries)
        }
        if new.hasLoadedEntries != old.hasLoadedEntries {
          scroll.scheduleMoveIfNeeded()
        }
      }
      .onChange(of: tree.filter.shown?.text) { _, text in
        if text != nil { scroll.request(.offset(0)) }
      }
      .onChange(of: tree.filter.isActive) { _, active in
        if !active, let id = tree.input.map(FileTree.inputRowID) ?? tree.selectedRowID {
          scroll.request(.revealRow(id: id, centered: true))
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
