import SwiftUI

struct RootScreen: View {
  @Environment(AppState.self) private var state

  var body: some View {
    @Bindable var state = state
    NavigationStack(path: $state.path) {
      HomeScreen()
        .asScreen()
        .environment(\.notice, state.notice(on: nil))
        .navigationDestination(for: Route.self) { route in
          AboveKeyboard { destination(route) }
            .asScreen()
            .environment(\.notice, state.notice(on: route))
        }
    }
    .foregroundStyle(Palette.text)
    .tint(Palette.accentBright)
  }

  @ViewBuilder private func destination(_ route: Route) -> some View {
    switch route {
    // id を付けないと、開いている詳細が別の詳細に替わっても SwiftUI は同じ画面とみなし、入力中のキーボードを引き継ぐ。
    case .detail(let subject): DetailScreen(subject: subject).id(subject)
    case .newConversation(let workspace): NewConversationScreen(workspace: workspace)
    case .worktreeSources(let workspace): WorktreeSourcesScreen(workspace: workspace)
    case .settings(let mac): SettingsScreen(opening: mac)
    case .addMac: AddMacScreen()
    case .confirmMac(let registration, let failure):
      ConfirmMacScreen(registration: registration, failure: failure)
    }
  }
}

private struct HomeScreen: View {
  @Environment(AppState.self) private var state

  var body: some View {
    TimelineView(.everyMinute) { _ in
      let agents = state.agents
      VStack(spacing: 0) {
        Group {
          switch state.root {
          case .agents: AgentsScreen(agents: agents, now: state.macs.now)
          case .workspaces: WorkspacesScreen(now: state.macs.now)
          }
        }
        .showingNotice()
        TabBar(waitingCount: agents.waiting.count)
      }
    }
    .ignoresSafeArea(.keyboard)
  }
}

extension View {
  fileprivate func asScreen() -> some View {
    VStack(spacing: 0) { self }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      .background { Backdrop() }
      .background(SwipeBack())
      .toolbarVisibility(.hidden, for: .navigationBar)
  }
}
