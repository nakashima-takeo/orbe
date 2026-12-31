import SwiftUI

struct NewConversationScreen: View {
  let workspace: WorkspaceRef

  @Environment(AppState.self) private var state
  @State private var picked: StartOption.ID?
  @State private var isPicking = false
  @State private var hasFailed = false

  var body: some View {
    let options = state.macs.startOptions(in: workspace)
    let option = options.first { $0.id == picked } ?? options.first { $0.isDefault }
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
      VStack(spacing: 10) {
        AgentPicker(options: options, selection: option, isOpen: $isPicking) { picked = $0 }
        VStack(spacing: 0) {
          if hasFailed {
            FailureLine(text: "指示を送信できませんでした。通信状況を確認してください。")
          }
          Composer(placeholder: "指示を入力…") { prompt in
            guard let option else { return }
            hasFailed = !state.start(in: workspace, agent: option.id, prompt: prompt)
          }
        }
      }
      .padding(.horizontal, 14)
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
          Text(selection?.label ?? "")
            .textStyle(14, line: 21, isMono: true)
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
