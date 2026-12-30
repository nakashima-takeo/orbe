import AppKit
import OrbeEditorCore

extension EditorPaneView {
  static func commitList(_ model: CommitTreeModel) -> RowList<CommitListSource> {
    RowList(
      source: CommitListSource(model: model), rowHeight: Theme.Layout.editorCommitListRowHeight)
  }

  func wireCommitDetails() {
    commitDetails.onEntryDidSettle = { [weak self] oid, _ in
      self?.commitDetailDidSettle(oid)
    }
  }

  func syncCommitTrees() {
    guard let session = faces?.editor else { return }
    let changesOid = session.commitOid(in: .changesCommit)
    scm.commitTree.setActive(
      changesOid, showingList: changesOid != nil && session.diff(in: .changesCommit) == nil)
    if let state = pullRequest.state, session.pullRequestState === state {
      let prOid = session.commitOid(in: .pullRequestCommit)
      pullRequest.commitTree.setActive(
        prOid, showingList: prOid != nil && session.diff(in: .pullRequestCommit) == nil)
    } else {
      pullRequest.commitTree.setActive(nil, showingList: false)
    }
  }

  @discardableResult
  func showCommitList(oid: String, origin: CommitOrigin) throws -> EditorDiffList? {
    guard let session = faces?.editor else { return nil }
    let id = DiffListID.commit(oid: oid, origin: origin)
    let slot = origin.slot
    let files = commitFileKeys(oid: oid, origin: origin)
    let lead: (any EditorDiffLead)? =
      session.heldDiffList(in: slot)?.id == id
      ? nil : makeCommitOverviewZone(oid: oid, origin: origin, language: session.surfaces.language)
    return try session.showDiffList(id, files: files, lead: lead)
  }

  func openCommitList(
    oid: String, origin: CommitOrigin, opening: ScmPanel.Opening, revealsRow: Bool = false
  ) {
    guard let faces else { return }
    do {
      _ = try showCommitList(oid: oid, origin: origin)
    } catch {
      SystemBeep.ring()
      return
    }
    commitDetails.load(oid)
    if revealsRow {
      revealListRow(.commit(oid: oid, origin: origin))
    } else {
      diffAwaitingRow = nil
    }
    faces.editor.selectScreen(origin.screen)
    focusBodyIfAsked(opening)
  }

  func openCommitFile(
    oid: String, file: GitCommitDetail.File, origin: CommitOrigin, opening: ScmPanel.Opening
  ) {
    guard let faces else { return }
    let detail = commitDetails.detail(oid: oid)
    let root = origin.screen == .pullRequest ? pullRequest.root : scm.root
    let key = EditorDiff.Key(
      root: root, path: file.path,
      kind: .commit(
        EditorDiff.CommitDiff(
          oid: oid, parent: detail?.firstParent, originalPath: file.originalPath, origin: origin)))
    do {
      try faces.editor.openDiff(key, returnTo: .dynamic(keeping: .commit(oid: oid, origin: origin)))
    } catch {
      SystemBeep.ring()
      return
    }
    diffAwaitingRow = nil
    faces.editor.selectScreen(origin.screen)
    focusBodyIfAsked(opening)
  }

  func openUnpushedCommit(_ oid: String) {
    guard let faces else { return }
    guard (try? showCommitList(oid: oid, origin: .changes)) != nil else {
      SystemBeep.ring()
      return
    }
    commitDetails.load(oid)
    faces.editor.selectScreen(.changes)
    if revealListRow(.commit(oid: oid, origin: .changes), expands: true) {
      returnFocus(to: .list)
    } else {
      scm.commitTree.select(nil)
      layoutSubtreeIfNeeded()
      focusEditor()
    }
  }

  func closeRemovedCommits(in session: EditorSession) -> Bool {
    closeRemovedPullRequestCommit(in: session) || closeRemovedGraphCommit(in: session)
  }

  private func closeRemovedGraphCommit(in session: EditorSession) -> Bool {
    guard let graph = scm.graph, let shownOid = session.commitOid(in: .changesCommit),
      !graph.commits.contains(where: { $0.oid == shownOid })
    else {
      graphCommitRemoval.clear()
      return false
    }
    if !graph.hasMore, !scm.unpushedCommits.contains(where: { $0.oid == shownOid }) {
      graphCommitRemoval.clear()
      session.closeDiff(in: .changesCommit)
      return true
    }
    let key = GraphCommitRemovalKey(graph: graph, head: scm.headPush?.commit, oid: shownOid)
    guard let token = graphCommitRemoval.begin(key) else { return false }
    scm.checkCommitInGraphScope(shownOid) { [weak self] inScope in
      guard let self, inScope == false, graphCommitRemoval.isCurrent(token),
        let session = faces?.editor, session.commitOid(in: .changesCommit) == shownOid,
        let graph = scm.graph, !graph.commits.contains(where: { $0.oid == shownOid })
      else { return }
      graphCommitRemoval.clear()
      session.closeDiff(in: .changesCommit)
    }
    return false
  }

  private func closeRemovedPullRequestCommit(in session: EditorSession) -> Bool {
    guard let state = pullRequest.state, let content = state.content,
      session.pullRequestState === state,
      let shownOid = session.commitOid(in: .pullRequestCommit),
      !content.commits.contains(where: { $0.oid == shownOid })
    else {
      pullRequestCommitRemoval.clear()
      return false
    }
    guard content.commitCount > content.commits.count else {
      pullRequestCommitRemoval.clear()
      session.closeDiff(in: .pullRequestCommit)
      return true
    }
    guard case .ready(_, let ends) = state.bounds, let repo = state.repo else {
      pullRequestCommitRemoval.clear()
      return false
    }
    let key = PullRequestCommitRemovalKey(
      state: ObjectIdentifier(state), ends: ends, oid: shownOid)
    guard let token = pullRequestCommitRemoval.begin(key) else { return false }
    repo.isCommitInRange(shownOid, after: ends.mergeBase, upTo: ends.head) { [weak self] inRange in
      guard let self, inRange == false, pullRequestCommitRemoval.isCurrent(token),
        let session = faces?.editor, pullRequest.state === state,
        session.pullRequestState === state,
        session.commitOid(in: .pullRequestCommit) == shownOid,
        let content = state.content, !content.commits.contains(where: { $0.oid == shownOid })
      else { return }
      pullRequestCommitRemoval.clear()
      session.closeDiff(in: .pullRequestCommit)
    }
    return false
  }

  func graphDidRead() {
    reconcileWithLists()
    refreshCurrentItem()
  }

  func commitDetailDidSettle(_ oid: String) {
    if let session = faces?.editor {
      for slot in DiffSlot.allCases where slot.mode == .commits {
        if let held = session.heldDiffList(in: slot),
          case .commit(let heldOid, let origin) = held.id,
          heldOid == oid,
          session.diff(in: slot) == nil,
          diffList === held.list
        {
          held.list.setFiles(commitFileKeys(oid: oid, origin: origin))
          held.list.redrawLead()
        }
      }
      if case .commit(let commit)? = diff?.id.kind, commit.oid == oid {
        diffList?.refreshHeaders()
      }
    }
    reconcileWithLists()
    refreshCurrentItem()
  }

  func commitFileKeys(oid: String, origin: CommitOrigin) -> [EditorDiff.Key] {
    guard let detail = commitDetails.detail(oid: oid) else { return [] }
    let root = origin.screen == .pullRequest ? pullRequest.root : scm.root
    return detail.files.map { file in
      EditorDiff.Key(
        root: root, path: file.path,
        kind: .commit(
          EditorDiff.CommitDiff(
            oid: oid, parent: detail.firstParent, originalPath: file.originalPath, origin: origin)))
    }
  }

  private func makeCommitOverviewZone(
    oid: String, origin: CommitOrigin, language: @escaping () -> Language
  ) -> CommitOverviewZone {
    let summary = commitSummary(oid: oid, origin: origin)
    let isUnpushed: () -> Bool =
      switch origin {
      case .changes: { [weak scm] in scm?.isCommitUnpushed(oid) ?? false }
      case .pullRequest: { false }
      }
    return CommitOverviewZone(
      summary: summary, store: commitDetails, isUnpushed: isUnpushed, language: language)
  }

  private func commitSummary(oid: String, origin: CommitOrigin) -> CommitSummary {
    let commits: [CommitSummary] =
      switch origin {
      case .changes: scm.commitTree.commits
      case .pullRequest: pullRequest.commitTree.commits
      }
    if let found = commits.first(where: { $0.oid == oid }) {
      return found
    }
    if origin == .changes, let unpushed = scm.unpushedCommitSummary(of: oid) {
      return unpushed
    }
    if let detail = commitDetails.detail(oid: oid) {
      return CommitSummary(
        oid: detail.oid, subject: detail.subject, author: detail.author,
        authoredAt: detail.authoredAt, isMerge: detail.isMerge,
        isUnpushed: origin == .changes && scm.isCommitUnpushed(oid))
    }
    return CommitSummary(
      oid: oid, subject: "", author: nil, authoredAt: nil, isMerge: false,
      isUnpushed: origin == .changes && scm.isCommitUnpushed(oid))
  }
}
