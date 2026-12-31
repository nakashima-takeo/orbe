import SwiftUI

struct RootScreen: View {
  @Environment(AppState.self) private var state

  var body: some View {
    @Bindable var state = state
    NavigationStack(path: $state.path) {
      HomeScreen()
        .asScreen()
        .navigationDestination(for: Route.self) { route in
          destination(route).asScreen()
        }
    }
    .foregroundStyle(Palette.text)
    .tint(Palette.accentBright)
    .overlay(alignment: .bottom) { notice }
  }

  @ViewBuilder private func destination(_ route: Route) -> some View {
    switch route {
    case .detail(let subject, let draft): DetailScreen(subject: subject, draft: draft)
    case .newConversation(let workspace): NewConversationScreen(workspace: workspace)
    case .settings(let mac): SettingsScreen(opening: mac)
    case .addMac: AddMacScreen()
    case .confirmMac(let registration, let hasFailed):
      ConfirmMacScreen(registration: registration, hasFailed: hasFailed)
    }
  }

  private var notice: some View {
    ZStack {
      if let text = state.notice {
        NoticeBar(text: text).id(text).transition(.opacity)
      }
    }
    .animation(.easeOut(duration: 0.2), value: state.notice)
    .padding(.horizontal, 14)
    .padding(.bottom, 66)
    .ignoresSafeArea(.keyboard)
  }
}

private struct HomeScreen: View {
  @Environment(AppState.self) private var state

  var body: some View {
    TimelineView(.everyMinute) { _ in
      let agents = state.agents
      VStack(spacing: 0) {
        switch state.root {
        case .agents: AgentsScreen(agents: agents, now: state.macs.now)
        case .workspaces: WorkspacesScreen(now: state.macs.now)
        }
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
