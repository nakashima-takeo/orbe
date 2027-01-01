import SwiftUI

struct WorktreeSourcesScreen: View {
  let workspace: WorkspaceRef

  @Environment(AppState.self) private var state
  @State private var kind = WorktreeSource.Kind.issue
  @State private var query = ""
  @State private var refreshes = 0

  var body: some View {
    let list = state.sourceList(in: workspace)
    let word = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let isSearching = !word.isEmpty
    VStack(spacing: 0) {
      if let header = state.header(of: workspace, title: "ブランチ・Issue・PR") {
        ScreenHeader(header)
      }
      ScrollView {
        LazyVStack(spacing: 0) {
          if !isSearching { PlaceRows(workspace: workspace, newBranch: list.newBranch) }
          ForEach(isSearching ? list.rows(matching: word) : list.rows(of: kind)) { row in
            SourceListRow(workspace: workspace, row: row)
          }
        }
      }
      .id(isSearching ? nil : kind)
      .scrollDismissesKeyboard(.immediately)
      .refreshable {
        await state.macs.read(.worktreeSources(workspace))
        refreshes += 1
      }
      .showingNotice()
      VStack(spacing: 0) {
        OutageNote().padding(.horizontal, 14).padding(.top, 12)
        if !isSearching { KindPicker(kind: $kind, latest: list.latest) }
        SearchField(prompt: "ブランチ・Issue・PR を検索", text: $query).padding(.top, 10)
      }
      .overlay(alignment: .top) { SeparatorLine() }
    }
    .environment(\.outage, state.macs.all[workspace.mac]?.outage)
    .task { await state.macs.keepReading(.worktreeSources(workspace)) }
    .task(id: refreshes) { await state.macs.keepReading(.latestWorktreeSources(workspace)) }
  }
}

private struct KindPicker: View {
  @Binding var kind: WorktreeSource.Kind
  let latest: Loading<WorktreeSources>

  var body: some View {
    HStack(spacing: 26) {
      ForEach(WorktreeSource.Kind.allCases, id: \.self) { kind in
        let isSelected = kind == self.kind
        Button {
          self.kind = kind
        } label: {
          UnderlinedTab(title: kind.name, isSelected: isSelected) {}
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
      }
      Spacer(minLength: 0)
      switch latest {
      case .loading: ProgressLine(text: "読み込み中")
      case .loaded: EmptyView()
      case .failed:
        Text(WorktreeSourceList.failedText)
          .textStyle(14, line: 21)
          .foregroundStyle(Palette.textSecondary)
      }
    }
    .padding(.horizontal, 20)
  }
}

private struct PlaceRows: View {
  let workspace: WorkspaceRef
  let newBranch: WorktreeSource.ID?

  var body: some View {
    VStack(spacing: 0) {
      if let newBranch {
        PlaceButton(workspace: workspace, place: .newBranch(newBranch)) {
          row(.plus, Palette.accent) {
            Text("新しいブランチで始める").textStyle(15, line: 23).foregroundStyle(Palette.accentBright)
            Text("ブランチ名を自動生成").textStyle(13, line: 20).foregroundStyle(Palette.textMuted)
          }
        }
      }
      PlaceButton(workspace: workspace, place: .folder) {
        row(.folder, Palette.textSecondary) {
          Text("worktree を作らない").textStyle(15, line: 23).fixedSize()
          FolderPath(workspace: workspace)
        }
      }
    }
    .lineLimit(1)
    .overlay(alignment: .bottom) { SeparatorLine() }
  }

  private func row(
    _ icon: Icon.Drawing, _ color: Color, @ViewBuilder _ texts: () -> some View
  ) -> some View {
    HStack(spacing: 11) {
      Icon(icon, size: 16, color: color)
      texts()
    }
    .frame(minHeight: 48)
  }
}

private struct PlaceButton<Label: View>: View {
  let workspace: WorkspaceRef
  let place: StartPlace
  @ViewBuilder let label: Label

  @Environment(AppState.self) private var state

  var body: some View {
    let chosen = state.worktree(in: workspace).place
    let isSelected = chosen.map { $0.source == place.source } == true
    Button {
      state.choose(place, in: workspace)
    } label: {
      label
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .background(isSelected ? Palette.selection : .clear)
    }
    .buttonStyle(RowButtonStyle())
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }
}

private struct SourceListRow: View {
  let workspace: WorkspaceRef
  let row: WorktreeSourceList.Row

  var body: some View {
    switch row {
    case .heading(let kind):
      Text(kind.name)
        .textStyle(14, line: 20, weight: .medium)
        .foregroundStyle(Palette.textSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(EdgeInsets(top: 14, leading: 20, bottom: 4, trailing: 20))
        .accessibilityAddTraits(.isHeader)
    case .loading: note { ProgressLine(text: "読み込み中") }
    case .status(let text): note { Text(text).textStyle(15, line: 23) }
    case .reason(let text, _):
      note {
        HStack(alignment: .top, spacing: 11) {
          Icon(.warning, size: 16, color: Palette.danger).padding(.top, 3.5)
          Text(text).textStyle(15, line: 23)
        }
      }
    case .source(let source):
      PlaceButton(workspace: workspace, place: .source(source)) {
        HStack(alignment: .top, spacing: 11) {
          Icon(source.kind.icon, size: 16, color: source.kind.color).padding(.top, 3)
          VStack(alignment: .leading, spacing: 1) {
            source.label(numbered: Palette.textMuted).textStyle(15, line: 23).lineLimit(2)
            if source.hasWorktree {
              Text("worktree あり").textStyle(13, line: 20).foregroundStyle(Palette.textMuted)
            }
          }
          .multilineTextAlignment(.leading)
        }
        .padding(.vertical, 10)
        .frame(minHeight: 44)
      }
    }
  }

  private func note(@ViewBuilder _ content: () -> some View) -> some View {
    content()
      .foregroundStyle(Palette.textSecondary)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.vertical, 14)
      .padding(.horizontal, 20)
  }
}

struct FolderPath: View {
  let workspace: WorkspaceRef

  @Environment(AppState.self) private var state

  var body: some View {
    Text(state.macs.all.workspace(workspace)?.path ?? "")
      .textStyle(13, line: 20, isMono: true)
      .foregroundStyle(Palette.textMuted)
      .lineLimit(1)
  }
}

extension WorktreeSource {
  func label(numbered color: Color) -> Text {
    let mono = Font(UIFont.text(14, isMono: true))
    guard let number else { return Text(title).font(mono) }
    let mark = Text(verbatim: "#\(number)").font(mono).foregroundStyle(color)
    return Text("\(mark) \(title)")
  }
}

extension WorktreeSource.Kind {
  fileprivate var icon: Icon.Drawing {
    switch self {
    case .branch: .branch
    case .issue: .issue
    case .pullRequest: .pullRequest
    }
  }

  fileprivate var color: Color {
    switch self {
    case .branch: Palette.textSecondary
    case .issue, .pullRequest: Palette.done
    }
  }
}
