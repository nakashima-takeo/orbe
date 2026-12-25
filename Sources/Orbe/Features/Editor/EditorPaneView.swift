import AppKit
import OrbeEditorCore
import SwiftUI

final class EditorPaneView: NSView {
  weak var group: TabGroup?
  var onPullRequestChange: () -> Void = {}
  let shell = EditorShellModel()
  private(set) var tree: FileTree
  let barHost: EditorBarHost
  let belowBar = EditorBelowBar()
  let barGround = NSView()
  let belowGround = NSView()
  var isPeeking = false {
    didSet {
      shell.isPeeking = isPeeking
      confirmHost.alphaValue = isPeeking ? 0 : 1
      if isPeeking { clearHoveredLink() }
    }
  }
  var underlayKind = EditorUnderlayKind.terminal {
    didSet { syncUnderlayKind(from: oldValue) }
  }
  let sideHost: EditorMenuHost<EditorSideRoot>
  let faceHost: NSHostingView<EditorFaceRoot>
  let pullRequestNoticeHost: NSHostingView<PrNoticeRoot>
  var body = EditorBody.empty
  var trackedPullRequestOverview: PullRequestOverviewSync?
  var lastReadyBounds: PullRequestReadyBounds?
  weak var changesListPendingSync: EditorDiffList?
  var inlineInputFocusCheck: Int?
  private weak var revealedDocument: EditorDocument?
  var watchedDiffList: EditorDiffList?
  enum AwaitingRow {
    case diff(EditorDiff.Key)
    case list(DiffListID, expands: Bool)
  }
  var diffAwaitingRow: AwaitingRow?
  var heldListFocus: EditorScreen?
  var treeMarkPressGuard: RowListPressGuard?
  var diffSplit = DiffSideSplit.even
  let selectionBanner = DiffSelectionBannerState()
  private(set) lazy var selectionBannerHost = DiffSelectionBannerHost(
    rootView: selectionBannerRoot())
  weak var boundDocument: EditorDocument?
  let search = EditorSearch()
  let findField = EditorFindField()
  let occurrences = EditorOccurrences()
  let projectSearch: ProjectSearch
  let searchResults: RowList<SearchResultsSource>
  var searchPlacedSelection: SearchPlacedSelection?
  private(set) var commitDetails: CommitDetailStore
  var graphCommitRemoval = CommitRemovalCheck<GraphCommitRemovalKey>()
  var pullRequestCommitRemoval = CommitRemovalCheck<PullRequestCommitRemovalKey>()
  private(set) var scm: ScmPanel
  private(set) var commitPopup: ScmCommitPopup
  private(set) var scmList: RowList<ScmListSource>
  private(set) var scmGraphList: RowList<CommitListSource>
  private(set) var pullRequest: PrPanel
  private(set) var pullRequestList: RowList<PrListSource>
  private(set) var pullRequestCommitList: RowList<CommitListSource>
  private(set) var reviewPopup: PrReviewPopup
  let itemList = EditorItemList()
  let itemListHost: EditorItemListHost
  private(set) lazy var openFilesList = OpenFilesList(pane: self)
  private(set) lazy var changedFilesList = ChangedFilesList(pane: self)
  var explorerLayout = ExplorerLayout()
  private(set) lazy var explorerMenuMark = MenuTargetMark<String> { [weak self] in
    self?.tree.menuTarget = $0
  }
  private(set) lazy var unpushedMenuMark = MenuTargetMark<String> { [weak self] in
    self?.scm.unpushedMenuTarget = $0
  }
  var itemButtonFrame: CGRect?
  var barChipFrames: [EditorScreen: CGRect] = [:]
  var onOpenURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
  let popup: EditorPopup
  private(set) lazy var dockHost = EditorDockHost(rootView: dockRoot())
  var popupReturn = FocusPlace.body
  var popupFocusWatch: EditorFocusWatch?
  let confirm = EditorConfirm()
  private(set) lazy var confirmHost = EditorConfirmHost(confirm: confirm, root: confirmRoot())
  var confirmReturn = FocusPlace.body
  var confirmFocusWatch: EditorFocusWatch?
  var actionButtonFrames: [UUID: CGRect] = [:]
  var eventMonitor: Any?
  var swallowedRepeat: String?
  var isCyclingScreens = false
  private(set) var sidebar = EditorSidebarState() {
    didSet { observeSidebar() }
  }
  var filesPanel = EditorShellModel.Panel.files {
    didSet { syncPanel() }
  }
  let sidebarHandle = ColumnResizeHandle()
  private(set) var localization = LocalizationStore(language: .systemDefault)
  private(set) var fontResolver = ChromeFontResolver()
  var settings: () -> EffectiveSettings = { EffectiveSettings(SettingsLayer()) }
  var translucency: ChromeTranslucency? {
    didSet { observeTranslucency() }
  }
  var linkHover: LinkHoverOverlay?

  init(root: String) {
    tree = FileTree(root: root)
    let projectSearch = ProjectSearch(root: root)
    self.projectSearch = projectSearch
    let searchResults = RowList(
      source: SearchResultsSource(search: projectSearch), rowHeight: Theme.Layout.editorSearchRow)
    self.searchResults = searchResults
    let commitDetails = CommitDetailStore(root: root)
    self.commitDetails = commitDetails
    let scm = ScmPanel(root: root, commitDetails: commitDetails)
    self.scm = scm
    let popup = EditorPopup()
    self.popup = popup
    let commitPopup = ScmCommitPopup(panel: scm, popup: popup)
    self.commitPopup = commitPopup
    let scmList = Self.scmList(scm)
    self.scmList = scmList
    let scmGraphList = Self.commitList(scm.commitTree)
    self.scmGraphList = scmGraphList
    let pullRequest = PrPanel(root: root, source: .gh(), commitDetails: commitDetails)
    self.pullRequest = pullRequest
    pullRequestList = Self.pullRequestList(pullRequest)
    pullRequestCommitList = Self.commitList(pullRequest.commitTree)
    let reviewPopup = PrReviewPopup(pullRequest: pullRequest.pullRequest, popup: popup)
    self.reviewPopup = reviewPopup
    barHost = EditorBarHost(
      rootView: EditorBarRoot(
        shell: shell, sidebar: sidebar, itemList: itemList, scm: scm, commitPopup: commitPopup,
        pullRequest: pullRequest.pullRequest, pullRequestPanel: pullRequest,
        reviewPopup: reviewPopup, findField: findField, localization: localization,
        fontResolver: fontResolver))
    sideHost = EditorMenuHost(
      rootView: EditorSideRoot(
        shell: shell, tree: tree, search: projectSearch, searchResults: searchResults, scm: scm,
        scmList: scmList, scmGraphList: scmGraphList, pullRequest: pullRequest,
        pullRequestList: pullRequestList, pullRequestCommitList: pullRequestCommitList,
        sidebar: sidebar, localization: localization, fontResolver: fontResolver))
    faceHost = NSHostingView(rootView: EditorFaceRoot(localization: localization, scm: scm))
    pullRequestNoticeHost = Self.pullRequestNoticeHost(pullRequest)
    itemListHost = EditorItemListHost(
      rootView: EditorItemListRoot(
        itemList: itemList, localization: localization, fontResolver: fontResolver,
        translucency: ChromeTranslucency()))
    super.init(frame: .zero)
    wantsLayer = true
    layerContentsRedrawPolicy = .onSetNeedsDisplay
    assembleViews()
    wireSidebarHandle()
    wireShell()
    wireSearch()
    wireTree()
    wireListMenus()
    wireProjectSearch()
    wireCommitDetails()
    wireSourceControl()
    wirePullRequest()
    wireItemList()
    wireDock()
    wireConfirm()
    observeSidebar()
    registerForDraggedTypes([.fileURL])
  }
  required init?(coder: NSCoder) { fatalError("not supported") }

  deinit {
    eventMonitor.map(NSEvent.removeMonitor)
  }

  override var isFlipped: Bool { true }

  func configure(
    translucency: ChromeTranslucency, localization: LocalizationStore,
    fontResolver: ChromeFontResolver, sidebar: EditorSidebarState
  ) {
    self.translucency = translucency
    self.localization = localization
    self.fontResolver = fontResolver
    self.sidebar = sidebar
    teardownLinkHover()
    installRoots()
    needsLayout = true
  }

  private func installRoots() {
    barHost.rootView = EditorBarRoot(
      shell: shell, sidebar: sidebar, itemList: itemList, scm: scm, commitPopup: commitPopup,
      pullRequest: pullRequest.pullRequest, pullRequestPanel: pullRequest,
      reviewPopup: reviewPopup, findField: findField, localization: localization,
      fontResolver: fontResolver)
    sideHost.rootView = EditorSideRoot(
      shell: shell, tree: tree, search: projectSearch, searchResults: searchResults, scm: scm,
      scmList: scmList, scmGraphList: scmGraphList, pullRequest: pullRequest,
      pullRequestList: pullRequestList, pullRequestCommitList: pullRequestCommitList,
      sidebar: sidebar, localization: localization, fontResolver: fontResolver)
    faceHost.rootView = faceRoot()
    pullRequestNoticeHost.rootView = pullRequestNoticeRoot()
    selectionBannerHost.rootView = selectionBannerRoot()
    diffList?.refreshHeaders()
    itemListHost.rootView = EditorItemListRoot(
      itemList: itemList, localization: localization, fontResolver: fontResolver,
      translucency: translucency ?? ChromeTranslucency())
    dockHost.rootView = dockRoot()
    confirmHost.root = confirmRoot()
    itemList.emoji = fontResolver.emojiFont
  }

  func sessionDidChange() {
    guard let group else { return }
    syncPanel()
    show(group.editor.body)
    refreshFace()
    diffList?.refreshHeaders()
    let active = group.editor.activeDocument
    if active !== revealedDocument {
      revealedDocument = active
      if let active { tree.reveal(active.url) }
    }
    syncPullRequestDiffPath()
    syncCommitTrees()
    reconcileWithLists()
    refreshCurrentItem()
    refreshOpenMarks()
  }

  func setRoot(_ root: String) {
    guard root != tree.root else { return }
    confirm.close(.itemGone)
    popup.close(.itemGone)
    tree.cancelInput()
    if tree.explorerFocus == .filter { reclaimSidebarFocus() }
    tree.isLive = false
    tree = FileTree(root: root)
    wireTree()
    if focusIsInSourceControl { reclaimSidebarFocus() }
    changesListPendingSync = nil
    scm.isShown = false
    scm.isLive = false
    commitDetails.isLive = false
    commitDetails.invalidate()
    graphCommitRemoval.clear()
    pullRequestCommitRemoval.clear()
    commitDetails = CommitDetailStore(root: root)
    wireCommitDetails()
    scm = ScmPanel(root: root, commitDetails: commitDetails)
    commitPopup = ScmCommitPopup(panel: scm, popup: popup)
    scmList = Self.scmList(scm)
    scmGraphList = Self.commitList(scm.commitTree)
    wireSourceControl()
    if focusIsInPullRequest || pullRequest.isFilterFocused { reclaimSidebarFocus() }
    lastReadyBounds = nil
    pullRequest.isShown = false
    pullRequest.isTracking = false
    pullRequest = PrPanel(root: root, source: .gh(), commitDetails: commitDetails)
    pullRequestList = Self.pullRequestList(pullRequest)
    pullRequestCommitList = Self.commitList(pullRequest.commitTree)
    reviewPopup = PrReviewPopup(pullRequest: pullRequest.pullRequest, popup: popup)
    wirePullRequest()
    projectSearch.setRoot(root, searchNow: showsSearchPanel && projectSearch.isLive)
    updateLiveness()
    installRoots()
    if let url = group?.editor.activeURL { tree.reveal(url) }
    refreshCurrentItem()
    refreshOpenMarks()
  }
}
