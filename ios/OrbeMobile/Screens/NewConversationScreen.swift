import SwiftUI

struct NewConversationScreen: View {
  let workspace: WorkspaceRef

  @Environment(AppState.self) private var state

  private var options: [StartOption] {
    if case .loaded(let options) = state.macs.startOptions(in: workspace) { options } else { [] }
  }

  var body: some View {
    @Bindable var state = state
    let operation = AppState.Operation.start(workspace)
    let worktree = state.worktree(in: workspace)
    let option =
      options.first { $0.id == state[opening: workspace].agent } ?? options.first { $0.isDefault }
      ?? options.first
    VStack(spacing: 0) {
      if let header = state.header(of: workspace, title: "新しい会話") { ScreenHeader(header) }
      OrbeMark(size: 56)
        .background {
          Glow(
            color: Palette.accent.opacity(0.2), radii: CGSize(width: 260, height: 200),
            reach: 0.75)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .showingNotice()
      VStack(spacing: 10) {
        VStack(spacing: 0) {
          if case .choice(let place) = worktree {
            WorktreeRow(workspace: workspace, place: place)
            SeparatorLine().padding(.horizontal, 10)
          }
          AgentPicker(options: options, selection: option, placeholder: placeholder) {
            state[opening: workspace].agent = $0
          }
          .disabled(options.isEmpty)
        }
        .lineLimit(1)
        .padding(.vertical, 2)
        .padding(.horizontal, 6)
        .background(Palette.surface, in: .rect(cornerRadius: 18, style: .circular))
        .disabled(state.isSending(operation))
        VStack(spacing: 0) {
          OutageNote()
          OperationFailureLine(operation: operation)
          Composer(
            placeholder: "指示を入力…", text: $state[opening: workspace].text,
            isSending: state.isSending(operation), canSend: option != nil && worktree.place != nil
          ) {
            guard let option, let place = worktree.place else { return }
            await state.start(in: workspace, at: place, agent: option.id)
          }
        }
      }
      .padding(.horizontal, 14)
    }
    .environment(\.outage, state.macs.all[workspace.mac]?.outage)
    .task { await state.macs.keepReading(.startOptions(workspace)) }
    .task { await state.macs.keepReading(.worktreeSources(workspace)) }
  }

  private var placeholder: String {
    switch state.macs.startOptions(in: workspace) {
    case .loading: "読み込み中"
    case .loaded: "始められるエージェントがありません"
    case .failed: "読み取れませんでした"
    }
  }
}

private struct WorktreeRow: View {
  let workspace: WorkspaceRef
  let place: Loading<StartPlace>

  @Environment(AppState.self) private var state

  var body: some View {
    Button {
      state.open(.worktreeSources(workspace))
    } label: {
      ChoiceRow(title: "worktree", icon: .forward) {
        switch place {
        case .loading: placeholder("読み込み中")
        case .failed: placeholder("読み取れませんでした")
        case .loaded(.newBranch): Text("新しいブランチ").textStyle(14, line: 21)
        case .loaded(.folder):
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("作らない").textStyle(14, line: 21)
            FolderPath(workspace: workspace)
          }
        case .loaded(.source(let source)):
          source.label(numbered: Palette.textSecondary).textStyle(14, line: 21)
        }
      }
    }
    .buttonStyle(RowButtonStyle())
  }

  private func placeholder(_ text: String) -> some View {
    Text(text).textStyle(14, line: 21).foregroundStyle(Palette.textMuted)
  }
}

private struct ChoiceRow<Value: View>: View {
  let title: String
  let icon: Icon.Drawing
  @ViewBuilder let value: Value

  var body: some View {
    HStack(spacing: 10) {
      Text(title)
        .textStyle(15, line: 23)
        .foregroundStyle(Palette.textSecondary)
        .frame(width: 96, alignment: .leading)
      value.frame(maxWidth: .infinity, alignment: .leading)
      Icon(icon, size: 14, color: Palette.textMuted)
    }
    .padding(.horizontal, 10)
    .frame(minHeight: 48)
  }
}

private struct AgentPicker: View {
  let options: [StartOption]
  let selection: StartOption?
  let placeholder: String
  let pick: (StartOption.ID) -> Void

  @State private var isOpen = false

  var body: some View {
    VStack(spacing: 0) {
      Button {
        isOpen.toggle()
      } label: {
        ChoiceRow(title: "エージェント", icon: .expand) {
          Text(selection?.label ?? placeholder)
            .textStyle(14, line: 21, isMono: selection != nil)
            .foregroundStyle(selection == nil ? Palette.textMuted : Palette.text)
        }
      }
      .buttonStyle(RowButtonStyle())
      .accessibilityExpanded(isOpen)
      if isOpen {
        VStack(spacing: 0) {
          ForEach(options) { option in optionRow(option) }
        }
        .padding(.bottom, 6)
      }
    }
  }

  private func optionRow(_ option: StartOption) -> some View {
    let isSelected = option.id == selection?.id
    return Button {
      pick(option.id)
      isOpen = false
    } label: {
      HStack(spacing: 10) {
        Text(option.label)
          .textStyle(14, line: 21, isMono: true)
          .frame(maxWidth: .infinity, alignment: .leading)
        if option.isDefault {
          Text("既定")
            .textStyle(13, line: 20, isMono: true)
            .foregroundStyle(Palette.textSecondary)
        }
      }
      .padding(.horizontal, 10)
      .frame(minHeight: 44)
      .background(
        isSelected ? Palette.selection : .clear, in: .rect(cornerRadius: 12, style: .circular))
    }
    .buttonStyle(RowButtonStyle())
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }
}
