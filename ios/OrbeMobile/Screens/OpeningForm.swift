import SwiftUI

struct OpeningForm: View {
  let target: Opening.Target

  @Environment(AppState.self) private var state

  private var options: [StartOption] {
    if case .loaded(let options) = state.macs.startOptions(in: target.workspace) {
      options
    } else {
      []
    }
  }

  var body: some View {
    @Bindable var state = state
    let operation = AppState.Operation.start(target)
    let worktree = state.worktree(for: target)
    let isReading = state.isReading(target)
    let isClosed = state.macs.all.hasRemoved(target.workspace)
    let option =
      options.first { $0.id == state[opening: target].agent } ?? options.first { $0.isDefault }
      ?? options.first
    VStack(spacing: 0) {
      if target.start != nil { OutageNote() }
      if let reason = state.reason(for: target) { FailureLine(text: reason).id(reason) }
      if !isClosed {
        VStack(spacing: 0) {
          if case .choice(let place) = worktree {
            WorktreeRow(target: target, place: place)
            SeparatorLine().padding(.horizontal, 10)
          }
          AgentPicker(options: options, selection: option, placeholder: placeholder) {
            state[opening: target].agent = $0
          }
          .disabled(options.isEmpty)
        }
        .lineLimit(1)
        .padding(.vertical, 2)
        .padding(.horizontal, 6)
        .background(Palette.surface, in: .rect(cornerRadius: 18, style: .circular))
        .disabled(state.isSending(operation) || isReading)
        .padding(.bottom, 10)
      }
      if let start = target.start {
        OperationFailureLine(operation: .dismiss(start))
      } else {
        OutageNote()
      }
      OperationFailureLine(operation: operation)
      Composer(
        placeholder: isReading ? "読み込み中" : "指示を入力…", text: $state[opening: target].text,
        isSending: state.isSending(operation), canEdit: !isReading,
        canSend: !isClosed && option != nil && worktree.place != nil,
        leading: {
          if let start = target.start {
            DismissButton(title: "削除", start: start, color: Palette.textSecondary)
              .disabled(state.isSending(operation))
          }
        },
        send: {
          guard let option, let place = worktree.place else { return }
          await state.start(target, at: place, agent: option.id)
        })
    }
    .padding(.horizontal, 14)
    // 優先しないと、高さを上の余白と半分ずつ分け合い、理由が長いときに入力欄の文が隠れる。
    .layoutPriority(1)
  }

  private var placeholder: String {
    switch state.macs.startOptions(in: target.workspace) {
    case .loading: "読み込み中"
    case .loaded: "始められるエージェントがありません"
    case .failed: "読み取れませんでした"
    }
  }
}

private struct WorktreeRow: View {
  let target: Opening.Target
  let place: Loading<StartPlace>

  @Environment(AppState.self) private var state

  var body: some View {
    Button {
      state.open(.worktreeSources(target))
    } label: {
      ChoiceRow(title: "worktree", icon: .forward) {
        switch place {
        case .loading:
          if let start = target.start.flatMap(state.macs.all.start), let name = start.name {
            SourceLabel(number: start.number, name: name, numberColor: Palette.textSecondary)
          } else {
            placeholder("読み込み中")
          }
        case .failed: placeholder("読み取れませんでした")
        case .loaded(.newBranch): Text("新しいブランチ").textStyle(14, line: 21)
        case .loaded(.folder):
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("作らない").textStyle(14, line: 21)
            FolderPath(workspace: target.workspace)
          }
        case .loaded(.source(let source)):
          SourceLabel(
            number: source.number, name: source.title, numberColor: Palette.textSecondary)
        case .loaded(.sent(_, let number, let name?)):
          SourceLabel(number: number, name: name, numberColor: Palette.textSecondary)
        case .loaded(.sent(_, let number?, nil)):
          SourceLabel(
            number: number, name: Self.unknownName, numberColor: Palette.textSecondary
          )
          .foregroundStyle(Palette.textMuted)
        case .loaded(.sent(_, nil, nil)): placeholder(Self.unknownName)
        }
      }
    }
    .buttonStyle(RowButtonStyle())
  }

  private static let unknownName = "名前を取得できませんでした"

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
