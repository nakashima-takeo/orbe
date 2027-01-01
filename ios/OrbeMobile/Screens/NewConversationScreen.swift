import SwiftUI

struct NewConversationScreen: View {
  let workspace: WorkspaceRef

  @Environment(AppState.self) private var state

  var body: some View {
    VStack(spacing: 0) {
      if let header = state.header(of: workspace, title: "新しい会話") { ScreenHeader(header) }
      OrbeMarkArea()
      OpeningForm(target: .new(in: workspace))
    }
    .environment(\.outage, state.macs.all[workspace.mac]?.outage)
    .task { await state.macs.keepReading(.startOptions(workspace)) }
    .task { await state.macs.keepReading(.worktreeSources(workspace)) }
  }
}
