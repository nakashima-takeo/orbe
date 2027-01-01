import AppKit
import OrbeEditorCore

extension EditorPaneView {
  var diffList: EditorDiffList? {
    if case .diff(let list) = body { return list }
    return nil
  }

  var diff: EditorDiff? { diffList?.single }

  var fittingDiffMode: EditorDiff.Mode { EditorDiff.Mode(bodyWidth: bodyRect.width) }

  func diffWidths(for list: EditorDiffList) -> DiffSideSplit.Widths {
    diffSplit.widths(in: bodyRect.width, dividerWidth: list.layout.divider.width)
  }

  func showDiff(_ list: EditorDiffList) {
    list.surfaceHost = self
    list.onChange = { [weak self, weak list] in
      guard let self, let list, diffList === list else { return }
      diffListDidChange()
    }
    list.onFocusChange = { [weak self] in self?.focusDidChange() }
    list.onConfirm = { [weak self, weak list] content, action in
      guard let self, let list, diffList === list else { return }
      confirm.show(content, confirm: action)
    }
    list.onHeaderPress = { [weak self] key, control in self?.headerDidPress(key, control) }
    list.onHeaderMenu = { [weak self, weak list] key in
      guard let self, let list else { return nil }
      return diffHeaderMenu(key, in: list)
    }
    list.onCommentMenu = { [weak self] target in self?.commentMenu(target) }
    list.onStageAction = { [weak self, weak list] key, action in
      guard let self, let list, diffList === list else { return }
      stageActionDidOccur(key, action, in: list)
    }
    list.onLineSelectionChange = { [weak self, weak list] change in
      guard let self, let list, diffList === list else { return }
      diffLineSelectionDidChange(in: list, change: change)
    }
    list.onDividerDrag = { [weak self] left in self?.moveDiffDivider(toLeft: left) }
    list.onDividerReset = { [weak self] in self?.evenDiffSides() }
    list.headerFacts = { [weak self] key, diff, shape in self?.headerFacts(key, diff, shape) }
    syncHeldDiffListBeforePresent(list)
    syncSelectionBanner(for: list)
    installBody(list.stack.view)
    list.present(fittingDiffMode, widths: diffWidths(for: list))
    list.refreshHeaders()
  }

  func syncHeldDiffListBeforePresent(_ list: EditorDiffList) {
    guard let session = faces?.editor,
      let held = DiffSlot.allCases.compactMap({ session.heldDiffList(in: $0) }).first(where: {
        $0.list === list
      })
    else { return }
    switch held.id {
    case .allChanges, .section:
      if changesListPendingSync === list {
        changesListPendingSync = nil
        let files = ScmBodyRules.files(of: held.id, root: scm.root, in: scm.changes)
        if list.files != files { list.setFiles(files) }
      }
      list.redrawLead()
    case .commit(let oid, let origin):
      if commitDetails.detail(oid: oid) != nil {
        let files = commitFileKeys(oid: oid, origin: origin)
        if list.files != files { list.setFiles(files) }
      }
      list.redrawLead()
    case .pullRequestOverview(let state):
      syncPullRequestOverviewList(list, of: state)
    }
  }

  func fitDiffMode() {
    let mode = fittingDiffMode
    guard let diffList, isFaceVisible, let presented = diffList.presented, presented != mode else {
      return
    }
    diffList.present(mode, widths: diffWidths(for: diffList))
  }

  func hideDiff(_ list: EditorDiffList) {
    list.onChange = nil
    list.onFocusChange = nil
    list.onConfirm = nil
    list.onHeaderPress = nil
    list.onHeaderMenu = nil
    list.onCommentMenu = nil
    list.onStageAction = nil
    list.onLineSelectionChange = nil
    list.onDividerDrag = nil
    list.onDividerReset = nil
    list.headerFacts = nil
    list.endReveal()
    list.stack.view.removeFromSuperview()
    list.dismiss()
  }

  private func diffListDidChange() {
    bindEditedDocument()
    diffList?.refreshHeaders()
    refreshCurrentItem()
    needsLayout = true
  }

  func layoutDiff(_ list: EditorDiffList, selectionScroll: SelectionScrollTransition? = nil) {
    let banner = selectionBannerHeight
    selectionBannerHost.isHidden = banner <= 0
    selectionBannerHost.frame = NSRect(
      x: bodyRect.minX, y: bodyRect.minY, width: bodyRect.width, height: banner)
    let previousScrollY = list.stack.verticalPosition
    list.stack.view.frame = diffStackRect
    applySelectionScroll(selectionScroll, for: list, previousScrollY: previousScrollY)
    list.setWidths(diffWidths(for: list))
  }

  func moveDiffDivider(toLeft left: CGFloat) {
    let dividerWidth = diffList?.layout.divider.width ?? Theme.Stroke.hairline
    guard diffSplit.moveDivider(toLeft: left, in: bodyRect.width, dividerWidth: dividerWidth) else {
      return
    }
    needsLayout = true
    layoutSubtreeIfNeeded()
  }

  func evenDiffSides() {
    guard diffSplit != .even else { return }
    diffSplit = .even
    needsLayout = true
    layoutSubtreeIfNeeded()
  }

  func syncUnderlayKind(from previous: EditorUnderlayKind) {
    guard underlayKind != previous else { return }
    shell.underlayKind = underlayKind
    refreshFace()
  }

  func refreshFace() {
    let isEmpty = if case .empty = body { true } else { false }
    if faceHost.isHidden == isEmpty { faceHost.isHidden = !isEmpty }
    let showsNotice = if case .pullRequestNotice = body { true } else { false }
    if pullRequestNoticeHost.isHidden == showsNotice {
      pullRequestNoticeHost.isHidden = !showsNotice
    }
    let screen = emptyScreen
    if faceHost.rootView.screen != screen || faceHost.rootView.underlayKind != underlayKind {
      faceHost.rootView = faceRoot()
    }
  }

  func faceRoot() -> EditorFaceRoot {
    EditorFaceRoot(
      localization: localization, screen: emptyScreen, scm: scm, underlayKind: underlayKind,
      onPress: { [weak self] in self?.focusEditor() })
  }

  private var emptyScreen: EditorEmptyView.Screen {
    faces?.editor.screen == .changes ? .changes : .files
  }

  func openDiff(_ key: EditorDiff.Key) throws {
    try openDiff(key, returnTo: .dynamic(keeping: returnList(of: key)))
  }

  func openDiff(_ key: EditorDiff.Key, returnTo target: EditorSession.DiffReturn) throws {
    guard let faces else { return }
    try faces.editor.openDiff(key, returnTo: target)
    revealRow(of: key)
    if diffAwaitingRow != nil {
      switch key.kind {
      case .workingTree, .staged, .allChanges: scm.select(nil)
      case .pullRequest, .commit: break
      }
    }
  }

  func returnList(of key: EditorDiff.Key) -> DiffListID? {
    switch key.kind {
    case .pullRequest(let state): .pullRequestOverview(state)
    case .commit(let commit): .commit(oid: commit.oid, origin: commit.origin)
    case .workingTree, .staged, .allChanges: ScmBodyRules.returnList(of: key, in: scm.changes)
    }
  }

  func showScmList(_ id: DiffListID) throws {
    guard let faces else { return }
    let session = faces.editor
    guard ScmBodyRules.canShow(id, in: scm.changes) else {
      session.closeDiff(in: id.slot)
      return
    }
    let lead: ScmListLead? =
      switch id {
      case .allChanges, .pullRequestOverview, .commit: nil
      case .section(let section) where session.heldDiffList(in: id.slot)?.id != id:
        ScmListLead(
          section: section, changes: { [weak self] in self?.scm.changes ?? .empty },
          language: { [weak self] in self?.localization.language ?? .systemDefault },
          perform: { [weak self] control in self?.scm.performBulk(control) },
          showAll: { [weak self] in self?.openScmList(.allChanges, .browse) })
      case .section: nil
      }
    changesListPendingSync = nil
    _ = try session.showDiffList(
      id, files: ScmBodyRules.files(of: id, root: scm.root, in: scm.changes), lead: lead)
  }

  private func revealRow(of key: EditorDiff.Key) {
    let revealed =
      switch key.kind {
      case .workingTree, .staged: scm.rowID(of: key).map { scm.reveal($0) } ?? false
      case .allChanges: false
      case .pullRequest(let state):
        pullRequest.state === state && pullRequest.reveal(file: key.path)
      case .commit(let commit):
        switch commit.origin {
        case .changes: scm.commitTree.reveal(.file(oid: commit.oid, path: key.path))
        case .pullRequest(let state):
          pullRequest.state === state
            && pullRequest.commitTree.reveal(.file(oid: commit.oid, path: key.path))
        }
      }
    diffAwaitingRow = revealed ? nil : .diff(key)
  }

  @discardableResult
  func revealListRow(_ id: DiffListID, expands: Bool = false) -> Bool {
    let revealed: Bool
    switch id {
    case .allChanges, .section:
      revealed = ScmBodyRules.row(of: id).map { scm.reveal($0) } ?? false
    case .pullRequestOverview(let state):
      if pullRequest.state === state, !pullRequest.layout.items.isEmpty {
        pullRequest.select(.overview)
        revealed = true
      } else {
        revealed = false
      }
    case .commit(let oid, let origin):
      switch origin {
      case .changes:
        if expands { scm.commitTree.expand(oid) }
        revealed = scm.commitTree.reveal(.commit(oid: oid))
        if !revealed, scm.graph != nil, !scm.isReadingGraph {
          scm.commitTree.select(nil)
          diffAwaitingRow = nil
          return false
        }
      case .pullRequest(let state):
        revealed = pullRequest.state === state && pullRequest.commitTree.reveal(.commit(oid: oid))
      }
    }
    diffAwaitingRow = revealed ? nil : .list(id, expands: expands)
    return revealed
  }

  func reconcileWithLists() {
    advanceListFocusHold()
    guard let faces else { return }
    let session = faces.editor
    if hasPullRequestAnswer {
      let switched = pullRequest.consumePullRequestSwitch()
      let stale = session.pullRequestState.map { $0 !== pullRequest.state } ?? false
      let orphaned = pullRequest.state == nil && session.diffMode(on: .pullRequest) != .primary
      if stale || orphaned || switched, session.resetDiffs(on: .pullRequest) {
        return
      }
    }
    if closeRemovedCommits(in: session) { return }
    if !scm.changesArePending, let held = session.heldDiffList(in: .changes),
      !ScmBodyRules.canShow(held.id, in: scm.changes)
    {
      session.closeDiff(in: .changes)
      return
    }
    reconcileAwaitingRow(in: session)
    reconcileAutoOpenedLists(in: session)
  }

  private func reconcileAwaitingRow(in session: EditorSession) {
    guard let awaiting = diffAwaitingRow else { return }
    switch awaiting {
    case .diff(let key):
      if session.diff(in: key.kind.slot)?.id == key {
        revealRow(of: key)
      } else {
        diffAwaitingRow = nil
      }
    case .list(let id, let expands):
      if session.diff(in: id.slot) == nil, session.heldDiffList(in: id.slot)?.id == id {
        revealListRow(id, expands: expands)
      } else {
        diffAwaitingRow = nil
      }
    }
  }

  private func reconcileAutoOpenedLists(in session: EditorSession) {
    guard isFaceVisible else { return }
    if session.screen == .changes {
      switch session.diffMode(on: .changes) {
      case .primary:
        if session.diffList(in: .changes) == nil, !scm.changesArePending,
          let id = ScmBodyRules.defaultList(scm.changes),
          (try? showScmList(id)) != nil
        {
          revealListRow(id)
        }
      case .commits:
        if session.diffList(in: .changesCommit) == nil, !scm.isUnavailable,
          let first = scm.graph?.commits.first,
          (try? showCommitList(oid: first.oid, origin: .changes)) != nil
        {
          commitDetails.load(first.oid)
          scm.commitTree.expand(first.oid)
          revealListRow(.commit(oid: first.oid, origin: .changes))
        }
      }
    }
    if session.screen == .pullRequest {
      switch session.diffMode(on: .pullRequest) {
      case .primary:
        if session.diffList(in: .pullRequest) == nil,
          let state = pullRequest.state, state.content != nil,
          (try? showPullRequestOverviewList(of: state)) != nil
        {
          revealListRow(.pullRequestOverview(state))
        }
      case .commits:
        if session.diffList(in: .pullRequestCommit) == nil,
          let state = pullRequest.state, let first = state.content?.commits.first,
          (try? showCommitList(oid: first.oid, origin: .pullRequest(state))) != nil
        {
          commitDetails.load(first.oid)
          pullRequest.commitTree.expand(first.oid)
          revealListRow(.commit(oid: first.oid, origin: .pullRequest(state)))
        }
      }
    }
  }

  private var hasPullRequestAnswer: Bool {
    if case .reading = pullRequest.pullRequest.answer { return false }
    return true
  }
}
