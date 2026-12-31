import SwiftUI

struct NewConversationScreen: View {
  let workspace: WorkspaceRef

  @Environment(AppState.self) private var state
  @State private var isPicking = false

  private var options: [StartOption] {
    if case .loaded(let options) = state.macs.startOptions(in: workspace) { options } else { [] }
  }

  var body: some View {
    @Bindable var state = state
    let operation = AppState.Operation.start(workspace)
    let option =
      options.first { $0.id == state[opening: workspace].agent } ?? options.first { $0.isDefault }
      ?? options.first
    VStack(spacing: 0) {
      if let header { ScreenHeader(header) }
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
        AgentPicker(
          options: options, selection: option, placeholder: placeholder, isOpen: $isPicking
        ) {
          state[opening: workspace].agent = $0
        }
        .disabled(options.isEmpty || state.isSending(operation))
        VStack(spacing: 0) {
          OutageNote()
          OperationFailureLine(operation: operation)
          Composer(
            placeholder: "指示を入力…", text: $state[opening: workspace].text,
            isSending: state.isSending(operation), canSend: option != nil
          ) {
            if let option { await state.start(in: workspace, agent: option.id) }
          }
        }
      }
      .padding(.horizontal, 14)
    }
    .environment(\.outage, state.macs.all[workspace.mac]?.outage)
    .task { await state.macs.keepReading(.startOptions(workspace)) }
  }

  private var placeholder: String {
    switch state.macs.startOptions(in: workspace) {
    case .loading: "読み込み中"
    case .loaded: "始められるエージェントがありません"
    case .failed: "読み取れませんでした"
    }
  }

  private var header: Detail.Header? {
    guard let mac = state.macs.all[workspace.mac] else { return nil }
    return Detail.Header(
      workspace: mac.contents?.workspaceName(workspace.id) ?? "", title: "新しい会話", agent: nil,
      mac: state.macs.all.label(for: mac), state: nil)
  }
}

private struct AgentPicker: View {
  let options: [StartOption]
  let selection: StartOption?
  let placeholder: String
  @Binding var isOpen: Bool
  let pick: (StartOption.ID) -> Void

  var body: some View {
    VStack(spacing: 0) {
      Button {
        isOpen.toggle()
      } label: {
        HStack(spacing: 10) {
          Text("エージェント")
            .textStyle(15, line: 23)
            .foregroundStyle(Palette.textSecondary)
            .frame(width: 96, alignment: .leading)
          Text(selection?.label ?? placeholder)
            .textStyle(14, line: 21, isMono: selection != nil)
            .foregroundStyle(selection == nil ? Palette.textMuted : Palette.text)
            .frame(maxWidth: .infinity, alignment: .leading)
          Icon(.expand, size: 14, color: Palette.textMuted)
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 48)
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
    .lineLimit(1)
    .padding(.vertical, 2)
    .padding(.horizontal, 6)
    .background(Palette.surface, in: .rect(cornerRadius: 18, style: .circular))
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
