import AppKit

extension EditorPaneView {
  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil {
      clearHoveredLink()
      confirm.close(.faceHidden)
      popup.close(.faceHidden)
    }
    super.viewWillMove(toWindow: newWindow)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil {
      teardownLinkHover()
      itemList.close(.faceHidden)
    }
    updateLiveness()
    updateEventMonitor()
  }

  override func viewDidHide() {
    super.viewDidHide()
    clearHoveredLink()
    itemList.close(.faceHidden)
    popup.close(.faceHidden)
    confirm.close(.faceHidden)
    updateLiveness()
  }

  override func viewDidUnhide() {
    super.viewDidUnhide()
    updateLiveness()
  }

  func updateLiveness() {
    let live = isFaceVisible
    tree.isLive = live
    projectSearch.isLive = live
    scm.isLive = live
    commitDetails.isLive = live
    updatePanelsShown()
    updateDiffWatching()
    if !live { diffList?.endReveal() }
    if live {
      group?.editor.prepareSurfaces()
      FileIcons.prepare(for: effectiveAppearance)
    }
    reconcileWithLists()
    needsLayout = true
  }

  var isFaceVisible: Bool { window != nil && !isHiddenOrHasHiddenAncestor }

  func updatePanelsShown() {
    let visible = isFaceVisible
    let screen = group?.editor.screen
    scm.isShown = visible && screen == .changes
    if !visible { pullRequest.isShown = false }
    pullRequest.isTracking = visible
    pullRequest.isShown = visible && screen == .pullRequest
    tree.isExplorerShown = visible && sidebar.isOpen && shell.panel == .files
  }

  func updateDiffWatching() {
    let next = isFaceVisible ? diffList : nil
    guard next !== watchedDiffList else { return }
    watchedDiffList?.setWatching(false)
    next?.setWatching(true)
    watchedDiffList = next
  }
}
