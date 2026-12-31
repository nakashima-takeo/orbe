import SwiftUI

struct TabBar: View {
  let waitingCount: Int

  var body: some View {
    HStack(spacing: 0) {
      TabBarItem(tab: .agents, label: "エージェント", drawing: .agents, badge: waitingCount)
      TabBarItem(tab: .workspaces, label: "ワークスペース", drawing: .workspaces, badge: 0)
    }
    .padding(EdgeInsets(top: 5, leading: 12, bottom: -6, trailing: 12))
    .background { Palette.base.opacity(0.92).ignoresSafeArea() }
    .overlay(alignment: .top) { SeparatorLine() }
  }
}

private struct TabBarItem: View {
  let tab: RootTab
  let label: String
  let drawing: Icon.Drawing
  let badge: Int

  @Environment(AppState.self) private var state

  var body: some View {
    let isSelected = state.root == tab
    let color = isSelected ? Palette.accentBright : Palette.textMuted
    Button {
      state.show(tab)
    } label: {
      VStack(spacing: 2) {
        Icon(drawing, size: 23, color: color)
          .overlay(alignment: .topLeading) {
            if badge > 0 { WaitingBadge(count: badge).offset(x: 15, y: -5) }
          }
        Text(label)
          .textStyle(12, line: 16, weight: .medium)
          .foregroundStyle(color)
      }
      .frame(maxWidth: .infinity, minHeight: 52)
    }
    .buttonStyle(RowButtonStyle())
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }
}

private struct WaitingBadge: View {
  let count: Int

  var body: some View {
    Text("\(count)")
      .textStyle(12, line: 18, weight: .bold)
      .foregroundStyle(Palette.onAccent)
      .padding(.horizontal, 4)
      .frame(minWidth: 18, minHeight: 18)
      .background(Palette.waiting, in: .capsule)
      .fixedSize()
  }
}
