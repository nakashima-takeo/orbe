import AppKit
import OrbeEditorCore

extension EditorPaneView {
  var sideWidth: CGFloat {
    sidebar.isOpen ? shownSidebarWidth + Theme.Stroke.hairline : 0
  }

  var shownSidebarWidth: CGFloat { min(sidebar.width, max(0, sidebarCeiling)) }

  var sidebarCeiling: CGFloat {
    bounds.width - Theme.Stroke.hairline - Theme.Layout.editorBodyMinWidth
  }

  func wireSidebarHandle() {
    sidebarHandle.shownWidth = { [weak self] in self?.shownSidebarWidth ?? 0 }
    sidebarHandle.onDrag = { [weak self] width in self?.resizeSidebar(to: width) }
    sidebarHandle.onRelease = { [weak self] in self?.sidebar.commit() }
    sidebarHandle.onDoubleClick = { [weak self] in self?.sidebar.resetWidth() }
  }

  func resizeSidebar(to width: CGFloat) {
    let ceiling = sidebarCeiling
    guard ceiling >= Theme.Layout.editorSidebarMinWidth else { return }
    let target = min(width, ceiling)
    guard target != shownSidebarWidth else { return }
    sidebar.setWidth(target)
    needsLayout = true
    layoutSubtreeIfNeeded()
  }

  func observeSidebar() {
    withObservationTracking {
      _ = sidebar.width
      _ = sidebar.isOpen
      _ = sidebar.pullRequestFilesAsTree
    } onChange: { [weak self] in
      let held = MainActor.assumeIsolated { self?.panelHoldingFocus }
      DispatchQueue.main.async {
        guard let self else { return }
        self.sidebarDidChange(held: held)
        self.observeSidebar()
      }
    }
  }

  func syncPanel() {
    syncScmTab()
    syncPrTab()
    let next = EditorShellModel.Panel(screen: group?.editor.screen ?? .files, files: filesPanel)
    guard next != shell.panel else { return }
    let held = panelHoldingFocus
    if next.screen != shell.panel.screen {
      confirm.close(.itemGone)
      popup.close(.itemGone)
    }
    shell.panel = next
    sidebarDidChange(held: held)
  }

  private func syncScmTab() {
    let next: ScmPanel.Tab =
      group?.editor.diffMode(on: .changes) == .commits ? .graph : .changes
    guard next != scm.tab else { return }
    if focusIsInSourceControl { reclaimSidebarFocus() }
    scm.willChangeTab()
    scm.applyTab(next)
  }

  private func syncPrTab() {
    let next: PrPanel.Tab =
      group?.editor.diffMode(on: .pullRequest) == .commits ? .commits : .files
    guard next != pullRequest.tab else { return }
    if focusIsInPullRequest || pullRequest.isFilterFocused { reclaimSidebarFocus() }
    pullRequest.willChangeTab()
    pullRequest.applyTab(next)
  }

  private func sidebarDidChange(held: EditorShellModel.Panel?) {
    needsLayout = true
    if !sidebar.isOpen || shell.panel != .files { tree.cancelInput() }
    if let held, !sidebar.isOpen || shell.panel != held { reclaimSidebarFocus() }
    if !sidebar.isOpen {
      scm.panelDidHide()
      pullRequest.panelDidHide()
    }
    updatePanelsShown()
    pullRequest.rebuild()
    syncPullRequestOverviewList()
    pushFindGround()
    refreshCurrentItem()
  }

  var panelHoldingFocus: EditorShellModel.Panel? {
    switch shell.panel {
    case .files: return tree.explorerFocus != nil ? .files : nil
    case .search: return focusIsInSearchPanel ? .search : nil
    case .sourceControl: return focusIsInSourceControl ? .sourceControl : nil
    case .pullRequest:
      return focusIsInPullRequest || pullRequest.isFilterFocused ? .pullRequest : nil
    }
  }

  var bodyRect: NSRect {
    let top = Theme.Layout.editorBar
    let left = min(sideWidth, bounds.width)
    return NSRect(
      x: left, y: top, width: bounds.width - left, height: max(0, bounds.height - top))
  }

  var dockRect: NSRect {
    let trailing = Theme.Layout.editorDockTrailing
    let width = max(0, min(Theme.Layout.editorDockWidth, bounds.width - trailing * 2))
    let top = Theme.Layout.editorBar + Theme.Layout.editorDockTop
    return NSRect(
      x: bounds.width - trailing - width, y: top, width: width,
      height: max(0, bounds.height - top - Theme.Layout.editorDockBottom))
  }

  var showsSelectionBanner: Bool { diffList?.lineSelection != nil }

  var selectionBannerHeight: CGFloat {
    showsSelectionBanner ? min(Theme.Layout.editorDiffSelectionBanner, bodyRect.height) : 0
  }

  var diffStackRect: NSRect {
    let banner = selectionBannerHeight
    return NSRect(
      x: bodyRect.minX, y: bodyRect.minY + banner, width: bodyRect.width,
      height: max(0, bodyRect.height - banner))
  }

  var bodyBandHeight: CGFloat {
    guard let diffList else { return 0 }
    let banner = selectionBannerHeight
    let header =
      diffList.hasStickyHeaderAtTop
      ? min(Theme.Layout.editorDiffHeader, max(0, bodyRect.height - banner)) : 0
    return banner + header
  }

  func assembleViews() {
    for view in [barGround, belowGround, belowBar] {
      view.wantsLayer = true
      view.autoresizingMask = []
    }
    addSubview(barGround)
    addSubview(belowBar)
    belowBar.addSubview(belowGround)
    for host in [sideHost, faceHost, pullRequestNoticeHost, barHost] as [NSView] {
      host.wantsLayer = true
      host.layer?.isOpaque = false
      host.autoresizingMask = []
      (host === barHost ? self : belowBar).addSubview(host)
    }
    for host in [sideHost, faceHost, pullRequestNoticeHost] as [NSView] {
      host.clipsToBounds = true
    }
    sidebarHandle.autoresizingMask = []
    sidebarHandle.highlight = ColumnResizeHandle.Highlight(
      color: Theme.Color.accentPrimary, width: Theme.Layout.editorResizeHighlight)
    belowBar.addSubview(sidebarHandle)
    selectionBannerHost.wantsLayer = true
    selectionBannerHost.layer?.isOpaque = false
    selectionBannerHost.autoresizingMask = []
    selectionBannerHost.clipsToBounds = true
    selectionBannerHost.isHidden = true
    belowBar.addSubview(selectionBannerHost, positioned: .below, relativeTo: sidebarHandle)
    dockHost.wantsLayer = true
    dockHost.layer?.isOpaque = false
    dockHost.autoresizingMask = []
    belowBar.addSubview(dockHost)
    confirmHost.autoresizingMask = []
    confirmHost.isHidden = true
    addSubview(confirmHost)
  }

  override func layout() {
    transactSurfaces {
      fitDiffMode()
      fitDocumentLook()
      placeBodySurfaces()
    }
    super.layout()
    let sideWidth = self.sideWidth
    let bar = Theme.Layout.editorBar
    let below = max(0, bounds.height - bar)
    barHost.frame = NSRect(x: 0, y: 0, width: bounds.width, height: min(bar, bounds.height))
    barGround.frame = barHost.frame
    belowBar.frame = bounds
    belowGround.frame = NSRect(x: 0, y: bar, width: bounds.width, height: below)
    sideHost.frame = NSRect(x: 0, y: bar, width: min(sideWidth, bounds.width), height: below)
    faceHost.frame = bodyRect
    pullRequestNoticeHost.frame = bodyRect
    sidebarHandle.isHidden =
      !sidebar.isOpen || sidebarCeiling < Theme.Layout.editorSidebarMinWidth
    sidebarHandle.frame = NSRect(
      x: sideWidth - (Theme.Stroke.hairline + Theme.Layout.editorSidebarHandle) / 2, y: bar,
      width: Theme.Layout.editorSidebarHandle, height: below)
    layoutDock()
    layoutLinkHover()
    layoutItemList()
    confirmHost.frame = bounds
    prepareBodyIfVisible()
  }

  func prepareBodyIfVisible() {
    guard isFaceVisible else { return }
    switch body {
    case .document(let shown): shown.document.prepareToShow()
    case .rendered(let shown): prepareRendered(shown)
    case .diff(let list): list.prepareToShow()
    case .pullRequestNotice, .empty: break
    }
  }

  func installBody(_ view: NSView) {
    view.autoresizingMask = []
    belowBar.addSubview(view, positioned: .below, relativeTo: sidebarHandle)
  }

  func placeBodySurfaces() {
    if case .document(let shown) = body { shown.view.frame = bodyRect }
    if let rendered, rendered.isShown { rendered.view.frame = bodyRect }
    if let diffList {
      layoutDiff(diffList)
    } else if !selectionBannerHost.isHidden {
      selectionBannerHost.isHidden = true
    }
  }

  var documentLook: SurfaceLook {
    .code(showsMinimap: bounds.width > Theme.Layout.editorMinimapHiddenWidth)
  }

  func fitDocumentLook() {
    guard isFaceVisible, let document else { return }
    documentLook.apply(to: document.surface)
  }

  func transactSurfaces(_ body: () -> Void, then: (() -> Void)? = nil) {
    guard let surfaces = group?.editor.surfaces else {
      body()
      then?()
      return
    }
    surfaces.transact(body, then: then)
  }
}
