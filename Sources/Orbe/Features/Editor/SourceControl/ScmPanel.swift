import AppKit

@MainActor @Observable
final class ScmPanel {
  static let graphPage = 50
  static let unpushedPage = 50

  let root: String
  let control: SourceControl
  let commitTree: CommitTreeModel
  private(set) var count = 0
  private(set) var opening: GitRepo.Opening?
  var isUnavailable: Bool { opening != nil && opening?.repo == nil }
  private(set) var branch: GitStatus.Branch?
  private(set) var changes = ScmChanges.empty
  private(set) var layout = ScmLayout.empty
  private(set) var rowsVersion = 0
  var graph: GitCommitGraph?
  var isReadingGraph = false
  var unpushed: GitUnpushedCommits?
  @ObservationIgnored var unpushedRows = SidebarRows(rowHeight: Theme.Layout.editorScmUnpushedRow)
  var unpushedMenuTarget: String?
  @ObservationIgnored var remotes: [String: String] = [:]
  var stagedLines: (key: Int, counts: GitLineCounts)?
  private(set) var tab = Tab.changes
  private(set) var filter = ""
  private(set) var selection: ScmRowID?
  private(set) var revealVersion = 0
  private(set) var isChangesListFocused = false
  var isFilterFocused = false
  private(set) var wantsChangesListFocus = false
  var isListFocused: Bool { tab == .graph ? commitTree.isFocused : isChangesListFocused }
  var wantsListFocus: Bool { tab == .graph ? commitTree.wantsFocus : wantsChangesListFocus }
  var composition = ""
  var isHeadPushed: Bool? {
    guard !headPushIsStale, let headPush, headPush.commit == branch?.commit else { return nil }
    return headPush.isPushed
  }

  @ObservationIgnored var onOpenRow: (ScmRowID, Opening) -> Void = { _, _ in }
  @ObservationIgnored var onChangesDidApply: (_ previous: ScmChanges?, _ emptied: Bool) -> Void =
    { _, _ in }
  @ObservationIgnored var onDiscard: ([ScmChanges.File]) -> Void = { _ in }
  @ObservationIgnored var menu: (ScmRowID) -> NSMenu? = { _ in nil }
  @ObservationIgnored var confirmComposition: () -> Void = {}
  @ObservationIgnored var onSelectTab: (Tab) -> Void = { _ in }
  @ObservationIgnored var onGraphDidRead: () -> Void = {}
  @ObservationIgnored var onHeadDidMove: () -> Void = {}
  @ObservationIgnored var onSelectUnpushedCommit: (String) -> Void = { _ in }
  @ObservationIgnored var onListStateChange: () -> Void = {}
  @ObservationIgnored var autoFetchEnabled: () -> Bool = { true }
  @ObservationIgnored let navigation = RowNavigationThrottle()
  @ObservationIgnored private(set) var liveFiles: RootFiles?
  @ObservationIgnored private(set) var autoFetch: ScmAutoFetch?
  private var buildJob = Job()
  @ObservationIgnored var ownWrites = ScmOwnWrites()
  private var changesAreStale = true
  private var buildsChanges = false
  @ObservationIgnored var graphLimit = ScmPanel.graphPage
  @ObservationIgnored var graphJob = Job()
  @ObservationIgnored var unpushedLimit = ScmPanel.unpushedPage
  @ObservationIgnored var unpushedJob = Job()
  @ObservationIgnored var headJob = Job()
  @ObservationIgnored var remotesJob = Job()
  @ObservationIgnored var isReadingStagedLines = false
  var headPush: (commit: String, isPushed: Bool)?
  var headPushIsStale = false

  struct Job {
    var isRunning = false
    var again = false
  }

  @ObservationIgnored var isLive = false {
    didSet {
      guard isLive != oldValue else { return }
      if isLive {
        let files = RootFiles.shared(for: root)
        liveFiles = files
        files.addObserver(self)
        resolveOpening()
        statusDidChange()
        if isShown { readGraphAndHead(remoteRefsMayHaveMoved: true) }
      } else {
        liveFiles?.removeObserver(self)
        liveFiles = nil
        decideAutoFetch()
      }
    }
  }

  enum Tab {
    case changes
    case graph
  }

  @ObservationIgnored var isShown = false {
    didSet {
      guard isShown != oldValue else { return }
      if isShown {
        requestBuild()
        readGraphAndHead(remoteRefsMayHaveMoved: true)
      } else {
        panelDidHide()
      }
    }
  }

  init(root: String, commitDetails: CommitDetailStore? = nil) {
    self.root = root
    control = SourceControl.shared(for: root)
    commitTree = CommitTreeModel(details: commitDetails ?? CommitDetailStore(root: root))
    control.addObserver(self)
    navigation.open = { [weak self] in self?.openSelection(.browse) }
    observeListState(listState)
  }

  var unpushedCommits: [GitUnpushedCommit] {
    unpushed?.commits ?? []
  }

  var unpushedCountHasMore: Bool {
    unpushed?.hasMore ?? false
  }

  func isCommitUnpushed(_ oid: String) -> Bool {
    if unpushed?.commits.contains(where: { $0.oid == oid }) == true { return true }
    return graph?.commits.first { $0.oid == oid }.map { !$0.isPushed } ?? false
  }

  func unpushedCommitSummary(of oid: String) -> CommitSummary? {
    guard let commit = unpushed?.commits.first(where: { $0.oid == oid }) else { return nil }
    return CommitSummary(
      oid: commit.oid, subject: commit.subject, author: commit.author,
      authoredAt: commit.authoredAt, isMerge: commit.isMerge, isUnpushed: true)
  }

  func checkCommitInGraphScope(_ oid: String, completion: @escaping (Bool?) -> Void) {
    guard let repo = liveFiles?.repo else { return completion(nil) }
    repo.isCommitInGraphScope(oid, completion: completion)
  }

  func resolveOpening() {
    guard let resolved = liveFiles?.opening else { return }
    opening = resolved
    if resolved.repo != nil { decideAutoFetch() }
  }

  func reopenIfFailed() {
    guard case .failed = opening, let liveFiles else { return }
    liveFiles.reopenIfFailed()
    opening = liveFiles.opening
  }

  func decideAutoFetch() {
    let next = liveFiles?.repo.map(ScmAutoFetch.shared(for:))
    if let autoFetch, autoFetch !== next { autoFetch.setWanted(false, by: self) }
    autoFetch = next
    next?.setWanted(autoFetchEnabled(), by: self)
  }

  var changesArePending: Bool {
    changesAreStale || (buildJob.isRunning && buildsChanges) || liveFiles?.status == nil
  }

  func statusDidChange() {
    guard liveFiles?.status != nil else { return }
    ownWrites.statusDidArrive()
    changesAreStale = true
    requestBuild()
  }

  private func requestBuild() {
    if buildJob.isRunning {
      buildJob.again = true
      return
    }
    build()
  }

  private func build() {
    guard let status = liveFiles?.status else { return }
    buildJob.isRunning = true
    let rows = isShown
    let built = rows && !changesAreStale ? changes : nil
    let builtFrom = built == nil ? ownWrites.statusNumber : ownWrites.rowsNumber
    buildsChanges = rows && built == nil
    if rows { changesAreStale = false }
    let branch = status.branch
    let filter = self.filter
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      guard rows else {
        let count = ScmChanges.count(status)
        return Self.deliver {
          self?.apply(branch: branch, count: count, changes: nil, layout: nil, builtFrom: builtFrom)
        }
      }
      let changes = built ?? ScmChanges.build(status)
      let layout = ScmLayout.build(changes, filter: filter)
      Self.deliver {
        self?.apply(
          branch: branch, count: changes.count, changes: built == nil ? changes : nil,
          layout: layout, builtFrom: builtFrom)
      }
    }
  }

  private nonisolated static func deliver(_ body: @escaping @MainActor () -> Void) {
    DispatchQueue.main.async { MainActor.assumeIsolated(body) }
  }

  private func apply(
    branch: GitStatus.Branch?, count: Int, changes: ScmChanges?, layout: ScmLayout?,
    builtFrom: Int
  ) {
    buildJob.isRunning = false
    buildsChanges = false
    let emptied = self.count > 0 && count == 0
    self.branch = branch
    self.count = count
    var previous: ScmChanges?
    var replaced: (changes: ScmChanges, layout: ScmLayout)?
    if let layout {
      replaced = (changes: self.changes, layout: self.layout)
      if let changes {
        previous = self.changes
        self.changes = changes
        if case .file(let section, let path)? = selection,
          changes.file(in: section, path: path) == nil
        {
          self.selection = nil
        }
        ownWrites.rowsDidApply(builtFrom: builtFrom)
      }
      self.layout = layout
      rowsVersion &+= 1
      stagedDidChange()
    }
    onChangesDidApply(previous, emptied)
    previous = nil
    if buildJob.again {
      buildJob.again = false
      build()
    }
    if let old = replaced {
      replaced = nil
      DispatchQueue.global(qos: .utility).async { withExtendedLifetime(old) {} }
    }
  }

  func applyTab(_ next: Tab) {
    guard next != tab else { return }
    tab = next
  }

  func willChangeTab() {
    panelDidHide()
  }

  func setFilter(_ text: String) {
    guard text != filter else { return }
    filter = text
    if isShown { requestBuild() }
  }

  func select(_ id: ScmRowID?, reveals: Bool = true) {
    selection = id
    if reveals, id != nil { revealVersion &+= 1 }
  }

  func requestListFocus() {
    if tab == .graph {
      commitTree.requestFocus()
    } else {
      wantsChangesListFocus = true
    }
  }

  func listFocusRequestDidApply() {
    wantsChangesListFocus = false
  }

  func cancelListFocusRequest() {
    if wantsChangesListFocus { wantsChangesListFocus = false }
    commitTree.cancelFocusRequest()
  }

  func listFocusDidChange(_ focused: Bool) {
    if !focused { navigation.drop() }
    isChangesListFocused = focused
  }

  func panelDidHide() {
    navigation.drop()
    if isChangesListFocused { isChangesListFocused = false }
    if isFilterFocused { isFilterFocused = false }
    if wantsChangesListFocus { wantsChangesListFocus = false }
    commitTree.panelDidHide()
  }
}
