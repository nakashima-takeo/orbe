import AppKit
import OrbeEditorCore
import SwiftUI

extension EditorPaneView {
  struct PullRequestOverviewSync {
    weak var list: EditorDiffList?
    weak var state: PullRequestState?
    var filesVersion: Int
    var asTree: Bool
    var root: String
    var viewedVersion: Int

    func matchesFiles(
      list: EditorDiffList, state: PullRequestState, filesVersion: Int, asTree: Bool, root: String
    ) -> Bool {
      self.list === list && self.state === state && self.filesVersion == filesVersion
        && self.asTree == asTree && self.root == root
    }

    func matchesViewed(list: EditorDiffList, state: PullRequestState, viewedVersion: Int) -> Bool {
      self.list === list && self.state === state && self.viewedVersion == viewedVersion
    }
  }

  struct PullRequestReadyBounds {
    weak var state: PullRequestState?
    let ends: PullRequestState.Ends

    func matches(state: PullRequestState, ends: PullRequestState.Ends) -> Bool {
      self.state === state && self.ends == ends
    }
  }

  static func pullRequestList(_ panel: PrPanel) -> RowList<PrListSource> {
    RowList(source: PrListSource(panel: panel), rowHeight: Theme.Layout.editorRow)
  }

  static func pullRequestNoticeHost(_ panel: PrPanel) -> NSHostingView<PrNoticeRoot> {
    NSHostingView(
      rootView: PrNoticeRoot(
        panel: panel, localization: LocalizationStore(language: .systemDefault),
        fontResolver: ChromeFontResolver()))
  }

  func pullRequestNoticeRoot() -> PrNoticeRoot {
    PrNoticeRoot(
      panel: pullRequest, localization: localization, fontResolver: fontResolver,
      onPress: { [weak self] in self?.focusEditor() })
  }

  func wirePullRequest() {
    pullRequestNoticeHost.rootView = pullRequestNoticeRoot()
    pullRequest.onSelectTab = { [weak self] tab in self?.selectPullRequestTab(tab) }
    pullRequest.commitTree.onOpenCommit = { [weak self] oid, opening in
      guard let self, let state = pullRequest.state else { return }
      openCommitList(oid: oid, origin: .pullRequest(state), opening: opening)
    }
    pullRequest.commitTree.onOpenFile = { [weak self] oid, file, opening in
      guard let self, let state = pullRequest.state else { return }
      openCommitFile(oid: oid, file: file, origin: .pullRequest(state), opening: opening)
    }
    pullRequest.commitTree.menu = { [weak self] commit in
      guard let self, let state = pullRequest.state else { return nil }
      return commitMenu(commit, origin: .pullRequest(state))
    }
    pullRequest.onOpenDiff = { [weak self] key, opening in self?.openScmDiff(key, opening) }
    pullRequest.fileMenu = { [weak self] path in self?.pullRequestFileMenu(path) }
    pullRequest.onShowOverview = { [weak self] in self?.showOverview() }
    pullRequest.onRevealThread = { [weak self] in
      self?.reveal(path: $0.path, thread: $0.thread, comment: $0.comment)
    }
    pullRequest.onPullRequestChange = { [weak self] in
      self?.syncPullRequestDiffPath()
      self?.reviewPopup.pullRequestDidChange()
      self?.reconcileWithLists()
      self?.syncCommitTrees()
      self?.syncPullRequestOverviewList()
      self?.reloadIncompletePrCommitsIfBoundsReady()
      self?.refreshCurrentItem()
      self?.onPullRequestChange()
    }
    pullRequest.onListStateChange = { [weak self] in self?.reconcileWithLists() }
    pullRequest.onFocusWillClose = { [weak self] in
      guard let self, focusIsInPullRequest || pullRequest.isFilterFocused else { return }
      reclaimSidebarFocus()
    }
    pullRequest.filesAsTree = { [weak self] in self?.sidebar.pullRequestFilesAsTree ?? true }
    pullRequest.onViewAsTree = { [weak self] asTree in
      self?.sidebar.setPullRequestFilesAsTree(asTree)
      self?.syncPullRequestOverviewList()
    }
    reviewPopup.onReveal = { [weak self] in
      self?.reveal(path: $0.path, thread: $0.thread, comment: $0.id)
    }
  }

  func selectPullRequestTab(_ tab: PrPanel.Tab) {
    guard let session = faces?.editor else { return }
    session.selectDiffMode(tab == .commits ? .commits : .primary, on: .pullRequest)
  }

  func reloadIncompletePrCommitsIfBoundsReady() {
    guard let state = pullRequest.state, case .ready(let ends, _) = state.bounds else { return }
    guard lastReadyBounds?.matches(state: state, ends: ends) != true else { return }
    lastReadyBounds = PullRequestReadyBounds(state: state, ends: ends)
    pullRequest.commitTree.reloadIncomplete()
  }

  var showsPullRequest: Bool { sidebar.isOpen && shell.panel == .pullRequest }

  func handlePullRequestKey(_ event: NSEvent) -> Bool {
    guard focusIsInPullRequest else { return false }
    guard event.modifierFlags.intersection([.command, .option, .control, .shift]) == [.command],
      event.specialKey == .upArrow
    else { return false }
    reviewPopup.requestOpen()
    return true
  }

  func syncPullRequestDiffPath() {
    let diff = faces?.editor.diff(in: .pullRequest)
    guard case .pullRequest(let state)? = diff?.id.kind, state === pullRequest.state else {
      pullRequest.diffPath = nil
      return
    }
    pullRequest.diffPath = diff?.id.path
  }

  @discardableResult
  func showPullRequestOverviewList(of state: PullRequestState) throws -> EditorDiffList? {
    guard let session = faces?.editor, state.content != nil else { return nil }
    let id = DiffListID.pullRequestOverview(state)
    let lead: (any EditorDiffLead)? =
      session.heldDiffList(in: .pullRequest)?.id == id
      ? nil : PrOverviewZone(panel: pullRequest, state: state, language: session.surfaces.language)
    return try session.showDiffList(id, files: pullRequestOverviewFiles(of: state), lead: lead)
  }

  func openPullRequestOverview(_ state: PullRequestState, _ opening: ScmPanel.Opening) {
    guard let faces else { return }
    do {
      guard try showPullRequestOverviewList(of: state) != nil else { return }
    } catch {
      SystemBeep.ring()
      return
    }
    revealListRow(.pullRequestOverview(state))
    faces.editor.selectScreen(.pullRequest)
    focusBodyIfAsked(opening)
  }

  func showOverview() {
    pullRequest.select(.overview)
    guard let state = pullRequest.state, state.content != nil else {
      faces?.editor.closeDiff(in: .pullRequest)
      return
    }
    if (try? showPullRequestOverviewList(of: state)) == nil { SystemBeep.ring() }
  }

  func syncPullRequestOverviewList() {
    guard let session = faces?.editor,
      let held = session.heldDiffList(in: .pullRequest),
      case .pullRequestOverview(let state) = held.id,
      diffList === held.list
    else { return }
    syncPullRequestOverviewList(held.list, of: state)
  }

  func syncPullRequestOverviewList(_ list: EditorDiffList, of state: PullRequestState) {
    let filesChanged =
      trackedPullRequestOverview?.matchesFiles(
        list: list, state: state, filesVersion: state.filesVersion, asTree: pullRequest.asTree,
        root: pullRequest.root) != true
    let viewedChanged =
      filesChanged
      || trackedPullRequestOverview?.matchesViewed(
        list: list, state: state, viewedVersion: state.viewedVersion) != true
    if filesChanged || viewedChanged {
      list.perform {
        if filesChanged {
          let files = pullRequestOverviewFiles(of: state)
          if list.files != files { list.setFiles(files) }
        }
        if viewedChanged {
          list.followMarks { state.isViewed($0.path) }
        }
      }
      trackedPullRequestOverview = PullRequestOverviewSync(
        list: list, state: state, filesVersion: state.filesVersion, asTree: pullRequest.asTree,
        root: pullRequest.root, viewedVersion: state.viewedVersion)
    }
    if pullRequest.state !== state || !state.isOpenPullRequest {
      list.endReveal()
    }
    prunePendingReveal(on: list, of: state)
    list.resumePendingRevealIfPresent()
  }

  private func prunePendingReveal(on list: EditorDiffList, of state: PullRequestState) {
    guard let pending = list.pendingReveal else { return }
    guard pullRequest.state === state, state.isOpenPullRequest else {
      list.endReveal()
      return
    }
    if state.stoppedAligning || state.boundsFailedForCurrentContent {
      list.endReveal()
      return
    }
    let headsMatched =
      state.content != nil && state.review != nil
      && state.content?.headCommit == state.review?.headCommit
    switch pending.target {
    case .thread(let threadID, _, _):
      if let thread = state.review?.threads.first(where: { $0.id == threadID }) {
        if state.currentPlacement(of: thread) == .unplaceable {
          list.endReveal()
        }
      } else if headsMatched {
        list.endReveal()
      }
    case .line:
      if headsMatched, !state.isReading, !state.isReadingReview,
        !state.changedFiles.contains(pending.key.path)
      {
        list.endReveal()
      }
    }
  }

  private func pullRequestOverviewFiles(of state: PullRequestState) -> [EditorDiff.Key] {
    state.changedFiles.order(asTree: pullRequest.asTree).files.map {
      EditorDiff.Key(root: pullRequest.root, path: $0.path, kind: .pullRequest(state))
    }
  }

  var focusIsInPullRequest: Bool {
    showsPullRequest && focusIsInSidebar
      && (pullRequest.isListFocused || heldListFocus == .pullRequest)
  }

  private func reveal(path: String, thread: String, comment: String) {
    guard let state = pullRequest.state, state.content != nil,
      let key = pullRequest.diffKey(of: path)
    else { return }
    do {
      guard try showPullRequestOverviewList(of: state) != nil else { return }
    } catch {
      SystemBeep.ring()
      return
    }
    revealListRow(.pullRequestOverview(state))
    faces?.editor.selectScreen(.pullRequest)
    syncPullRequestOverviewList()
    layoutSubtreeIfNeeded()
    focusEditor()
    guard let diffList else { return }
    diffList.reveal(
      .thread(thread, comment: comment, highlight: true), in: key, motion: .editorSmooth)
    prunePendingReveal(on: diffList, of: state)
  }
}
