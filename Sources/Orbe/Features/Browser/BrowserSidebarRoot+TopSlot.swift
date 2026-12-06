import SwiftUI

/// `BrowserSidebarRoot` の最上部スロット（自由スペース＝Favorites / ローカルスペース＝LIVE 自動検知）。
extension BrowserSidebarRoot {
  @ViewBuilder
  func topSlot(space: BrowserSpace, activeTabId: UUID?, activeLiveId: UUID?) -> some View {
    switch space.kind {
    case .free:
      let favorites = store.tabs(in: space.id, section: .favorite)
      if !favorites.isEmpty {
        let columns = Array(
          repeating: GridItem(.flexible(), spacing: Theme.Space.note), count: 4)
        LazyVGrid(columns: columns, spacing: Theme.Space.note) {
          ForEach(favorites) { tab in
            BrowserFavoriteTile(
              tab: tab, isActive: tab.id == activeTabId,
              hasUnderlyingHandoffPage: handoffStateStore.states[tab.id]?.hasUnderlyingPage == true,
              localization: localization,
              onSelect: { actions.onSelectTab(tab.id) },
              onMenuAction: { actions.onTabMenuAction($0, tab.id) })
          }
        }
        .padding(.top, 2)
        .padding(.horizontal, 10)
        .padding(.bottom, Theme.Space.step)
      }
    case .local:
      if let workspaceId = space.workspaceId {
        BrowserSidebarLiveSection(
          entries: liveStore.entries(for: workspaceId),
          activeLiveId: activeLiveId,
          retainedRuntimeIds: liveStore.retainedRuntimeIds,
          localization: localization,
          onSelect: actions.onSelectLive,
          onRemoveStopped: actions.onRemoveStoppedLive,
          onMenuAction: actions.onLiveMenuAction)
      }
    }
  }
}
