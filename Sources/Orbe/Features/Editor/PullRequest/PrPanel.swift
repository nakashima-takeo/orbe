import AppKit

@MainActor @Observable
final class PrPanel {
  enum Tab {
    case files
    case commits
  }

  let root: String
  let pullRequest: BranchPullRequest
  let commitTree: CommitTreeModel
  private(set) var tab = Tab.files
  var isDescriptionOpen = false
  var isChecksOpen = false
  private(set) var filter = PrFilter()
  private(set) var closedFolders: Set<String> = []
  private(set) var filterClosedFolders: Set<String> = []
  var diffPath: String? {
    didSet { if diffPath != oldValue { rebuild() } }
  }
  private(set) var layout = PrLayout.empty
  private(set) var selection: PrRowID?
  private(set) var isFilesListFocused = false
  var isFilterFocused = false
  private(set) var filesFocusRequest = false
  var isListFocused: Bool { tab == .commits ? commitTree.isFocused : isFilesListFocused }
  var focusRequest: Bool { tab == .commits ? commitTree.wantsFocus : filesFocusRequest }

  @ObservationIgnored var onSelectTab: (Tab) -> Void = { _ in }
  @ObservationIgnored var onFocusWillClose: () -> Void = {}
  @ObservationIgnored var onOpenDiff: (EditorDiff.Key, ScmPanel.Opening) -> Void = { _, _ in }
  @ObservationIgnored var fileMenu: (String) -> NSMenu? = { _ in nil }
  @ObservationIgnored var onShowOverview: () -> Void = {}
  @ObservationIgnored var onRevealThread: (PullRequestState.UnresolvedThread) -> Void = { _ in }
  @ObservationIgnored var onPullRequestChange: () -> Void = {}
  @ObservationIgnored var onListStateChange: () -> Void = {}
  @ObservationIgnored var filesAsTree: () -> Bool = { true }
  @ObservationIgnored var onViewAsTree: (Bool) -> Void = { _ in }
  @ObservationIgnored var onOpenURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
  @ObservationIgnored let navigation = RowNavigationThrottle()
  @ObservationIgnored private var builtFilesFrom: FilesLayoutKey?
  @ObservationIgnored private var builtCommitsFrom: CommitLayoutKey?
  private var builtVersion = 0
  @ObservationIgnored private var shownState: ObjectIdentifier?
  @ObservationIgnored private var settledState: ObjectIdentifier?
  @ObservationIgnored private var didSwitchPullRequest = false

  private struct FilesLayoutKey: Equatable {
    let stateID: ObjectIdentifier?
    let content: GitHubPullRequestContent?
    let asTree: Bool
    let closedFolders: Set<String>
    let filter: PrFilter
    let keep: String?
    let viewedVersion: Int?
    let commentCounts: [String: Int]?
  }

  private struct CommitLayoutKey: Equatable {
    let stateID: ObjectIdentifier?
    let commits: [GitHubPullRequestContent.Commit]?
    let commitCount: Int?
  }

  @ObservationIgnored var isTracking = false {
    didSet {
      guard isTracking != oldValue else { return }
      if isTracking {
        pullRequest.addObserver(self)
        pullRequest.beginTracking()
        rebuild()
      } else {
        pullRequest.removeObserver(self)
        pullRequest.endTracking()
      }
    }
  }

  @ObservationIgnored var isShown = false {
    didSet {
      guard isShown != oldValue else { return }
      if isShown {
        pullRequest.beginWatching()
        rebuild()
      } else {
        pullRequest.endWatching()
        panelDidHide()
      }
    }
  }

  init(root: String, source: PullRequestSource, commitDetails: CommitDetailStore? = nil) {
    self.root = root
    pullRequest = BranchPullRequest.shared(for: root, source: source)
    commitTree = CommitTreeModel(details: commitDetails ?? CommitDetailStore(root: root))
    navigation.open = { [weak self] in self?.openSelection(.browse) }
    observeListState(listState)
  }

  var state: PullRequestState? { pullRequest.state }

  var asTree: Bool { filesAsTree() }

  func consumePullRequestSwitch() -> Bool {
    guard didSwitchPullRequest else { return false }
    didSwitchPullRequest = false
    return true
  }

  func rebuild() {
    let hadRows = !layout.items.isEmpty || commitTree.hasSelectableRows
    let previousFilesEmpty = layout.items.isEmpty
    let content = state?.content
    if content == nil {
      if hadRows { onFocusWillClose() }
      panelDidHide()
    }
    let reset = resetIfPullRequestChanged()
    updateSettledPullRequest()
    if reset {
      builtFilesFrom = nil
      builtCommitsFrom = nil
    }
    rebuildFiles(content, reset: reset, previousFilesEmpty: previousFilesEmpty)
    rebuildCommits(content)
  }

  private func rebuildFiles(
    _ content: GitHubPullRequestContent?, reset: Bool, previousFilesEmpty: Bool
  ) {
    let key = filesLayoutKey(content)
    guard key != builtFilesFrom else { return }
    builtFilesFrom = key
    let previous = layout
    layout = content.map { buildLayout($0, key) } ?? .empty
    builtVersion += 1
    if previousFilesEmpty || reset, !layout.items.isEmpty, selection == nil, diffPath == nil {
      selection = .overview
    }
    guard let selection, layout.index[selection] == nil else { return }
    self.selection = layout.reselect(selection, from: previous) { [self] row in
      if case .folder(_, _, _, let isOpen, _) = layout.items[row] { !isOpen } else { false }
    }
  }

  private func rebuildCommits(_ content: GitHubPullRequestContent?) {
    let key = CommitLayoutKey(
      stateID: state.map(ObjectIdentifier.init), commits: content?.commits,
      commitCount: content?.commitCount)
    guard key != builtCommitsFrom else { return }
    builtCommitsFrom = key
    guard let content else {
      commitTree.setCommits([], leadingNote: nil, hasMore: false)
      return
    }
    let summaries = content.commits.map {
      CommitSummary(
        oid: $0.oid, subject: $0.headline, author: $0.author, authoredAt: $0.authoredAt,
        isMerge: $0.isMerge, isUnpushed: false)
    }
    let hidden = content.commitCount - content.commits.count
    commitTree.setCommits(
      summaries, leadingNote: hidden > 0 ? .olderCommits(hidden) : nil, hasMore: false)
  }

  private func filesLayoutKey(_ content: GitHubPullRequestContent?) -> FilesLayoutKey {
    FilesLayoutKey(
      stateID: state.map(ObjectIdentifier.init), content: content, asTree: asTree,
      closedFolders: filter.isActive ? filterClosedFolders : closedFolders, filter: filter,
      keep: filter.isActive ? diffPath : nil,
      viewedVersion: filter.unviewedOnly ? state?.viewedVersion : nil,
      commentCounts: filter.commentedOnly ? state?.placements.commentCounts : nil)
  }

  private func buildLayout(_ content: GitHubPullRequestContent, _ key: FilesLayoutKey) -> PrLayout {
    let files = state?.changedFiles ?? .empty
    let viewed = state?.viewedSnapshot
    let counts = state?.placements.commentCounts ?? [:]
    let filter = key.filter
    return PrLayout.build(
      files.order(asTree: key.asTree).files, asTree: key.asTree,
      matches: { file in
        if filter.unviewedOnly, viewed?.contains(file.path) == true { return false }
        if filter.commentedOnly, counts[file.path, default: 0] == 0 { return false }
        guard !filter.text.isEmpty else { return true }
        let name = (file.path as NSString).lastPathComponent
        return name.range(of: filter.text, options: .caseInsensitive) != nil
      }, keep: key.keep, isClosed: key.closedFolders.contains)
  }

  private func resetIfPullRequestChanged() -> Bool {
    let current = state.map(ObjectIdentifier.init)
    guard current != shownState else { return false }
    let hadState = shownState != nil
    shownState = current
    guard hadState else { return false }
    filter = PrFilter()
    closedFolders = []
    filterClosedFolders = []
    selection = nil
    isDescriptionOpen = false
    isChecksOpen = false
    navigation.drop()
    commitTree.reset()
    return true
  }

  private func updateSettledPullRequest() {
    if case .reading = pullRequest.answer { return }
    let current = state.map(ObjectIdentifier.init)
    if settledState != nil, current != settledState {
      didSwitchPullRequest = true
    }
    settledState = current
  }

  var rowsVersion: Int {
    var hasher = Hasher()
    hasher.combine(builtVersion)
    hasher.combine(state.map(ObjectIdentifier.init))
    hasher.combine(state?.viewedVersion)
    hasher.combine(state?.placements.commentCounts)
    return hasher.finalize()
  }

  var matchesNothing: Bool { filter.isActive && layout.matchCount == 0 }

  func applyTab(_ next: Tab) {
    guard next != tab else { return }
    tab = next
  }

  func willChangeTab() {
    panelDidHide()
  }

  func setFilterText(_ text: String) {
    update { $0.text = text }
  }

  func toggleUnviewedOnly() {
    update { $0.unviewedOnly.toggle() }
  }

  func toggleCommentedOnly() {
    update { $0.commentedOnly.toggle() }
  }

  private func update(_ change: (inout PrFilter) -> Void) {
    var next = filter
    change(&next)
    guard next != filter else { return }
    filter = next
    filterClosedFolders = []
    rebuild()
  }

  func toggleFolder(at row: Int, in layout: PrLayout) {
    guard row < layout.items.count,
      case .folder(let path, let names, _, let isOpen, _) =
        layout.items[row]
    else { return }
    let covered = PrLayout.coveredPaths(path, levels: names.count)
    if filter.isActive {
      if isOpen { filterClosedFolders.insert(path) } else { filterClosedFolders.subtract(covered) }
    } else {
      if isOpen { closedFolders.insert(path) } else { closedFolders.subtract(covered) }
    }
    rebuild()
  }

  func select(_ id: PrRowID?) {
    selection = id
  }

  func reveal(file path: String) -> Bool {
    for case .folder(let folder) in PrLayout.ancestors(of: .file(path)) {
      closedFolders.remove(folder)
      filterClosedFolders.remove(folder)
    }
    rebuild()
    guard layout.index[.file(path)] != nil else { return false }
    selection = .file(path)
    return true
  }

  func requestFocus() {
    if tab == .commits {
      commitTree.requestFocus()
    } else {
      filesFocusRequest = true
    }
  }

  func focusRequestDidApply() { filesFocusRequest = false }

  func cancelFocusRequest() {
    if filesFocusRequest { filesFocusRequest = false }
    commitTree.cancelFocusRequest()
  }

  func focusDidChange(_ focused: Bool) {
    if !focused { navigation.drop() }
    isFilesListFocused = focused
  }

  func panelDidHide() {
    navigation.drop()
    if isFilesListFocused { isFilesListFocused = false }
    if isFilterFocused { isFilterFocused = false }
    if filesFocusRequest { filesFocusRequest = false }
    commitTree.panelDidHide()
  }
}
