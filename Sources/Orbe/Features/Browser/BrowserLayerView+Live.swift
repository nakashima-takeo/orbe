import AppKit

/// `BrowserLayerView` の `LIVE` サイドバー操作ハンドラ。
extension BrowserLayerView {
  func selectLiveFromSidebar(_ entryId: UUID) {
    guard session.canSelectLiveEntry(entryId) else { return }
    closePopover()
    endURLEditingKeepingFocus()
    _ = session.selectLiveEntry(entryId)
    closeSidebarOverlay(focusingBrowser: false)
    focusBrowser()
  }

  func removeStoppedLiveFromSidebar(_ entryId: UUID) {
    closePopover()
    endURLEditingKeepingFocus()
    _ = session.removeStoppedLiveEntry(entryId)
    focusBrowser()
  }

  func handleLiveMenuAction(_ action: BrowserContextMenu.LiveAction, entryId: UUID) {
    switch action {
    case .open:
      selectLiveFromSidebar(entryId)
    case .copyURL:
      closePopover()
      endURLEditingKeepingFocus()
      if session.copyLiveURL(entryId) != nil {
        showToast(localization.string(.browserToastCopiedURL))
      }
      focusBrowser()
    case .openExternal:
      closePopover()
      endURLEditingKeepingFocus()
      if session.openLiveEntryExternally(entryId) != nil {
        showOpenedExternalToast()
      }
      focusBrowser()
    case .closeRunning:
      closePopover()
      endURLEditingKeepingFocus()
      _ = session.closeRunningLiveEntry(entryId)
      focusBrowser()
    case .removeStopped:
      removeStoppedLiveFromSidebar(entryId)
    }
  }
}
