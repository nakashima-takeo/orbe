import AppKit
import OrbeEditorCore

extension EditorPaneView {
  var headerSubject: DiffFileHeader.Subject? {
    diff.map(DiffFileHeader.Subject.init)
  }

  func headerFacts(
    _ key: EditorDiff.Key, _ diff: EditorDiff?, _ shape: EditorDiffList.Shape
  ) -> DiffHeaderFacts {
    let subject =
      diff.map(DiffFileHeader.Subject.init)
      ?? DiffFileHeader.Subject(key: key, usesDocument: false, mark: .none)
    let unavailable = if case .unavailable? = diff?.content { true } else { false }
    let navigation: DiffHeaderNavigation =
      switch shape {
      case .single:
        switch key.kind {
        case .workingTree, .staged, .allChanges: .back(.list)
        case .pullRequest: .back(.overview)
        case .commit(let commit): .back(.commit(commit.shortSha))
        }
      case .files: .path
      }
    let unresolved =
      if case .pullRequest(let state) = key.kind {
        state.placements.unresolvedCounts[key.path] ?? 0
      } else {
        0
      }
    return DiffHeaderFacts(
      header: subject.header(scm: scm, commitDetails: commitDetails),
      lineCounts: unavailable ? nil : subject.lineCounts(scm: scm, commitDetails: commitDetails),
      navigation: navigation, unresolvedCount: unresolved,
      stageState: stageState(for: key, diff: diff))
  }

  func stageState(for key: EditorDiff.Key, diff: EditorDiff?) -> DiffHeaderStageState? {
    guard key.kind.usesStageGutter else { return nil }
    let stagedFile = scm.changes.file(in: .staged, path: key.path)
    let unstagedFile = scm.changes.file(in: .changes, path: key.path)
    if unstagedFile?.isConflicted == true { return nil }
    switch key.kind {
    case .staged:
      return stagedFile != nil ? .staged : nil
    case .workingTree:
      return unstagedFile.map { .unstaged(canStage: $0.canStage, canDiscard: $0.canDiscard) }
    case .allChanges:
      switch (stagedFile, unstagedFile) {
      case (.some, nil):
        return .staged
      case (.some, let unstaged?):
        return .partial(diff?.stageProgress, canStage: unstaged.canStage)
      case (nil, let unstaged?):
        return .unstaged(canStage: unstaged.canStage, canDiscard: unstaged.canDiscard)
      case (nil, nil):
        return nil
      }
    case .pullRequest, .commit:
      return nil
    }
  }

  func headerDidPress(_ key: EditorDiff.Key, _ control: DiffHeaderControl) {
    switch control {
    case .check, .viewed: toggleViewed(key)
    case .openFile: open(key.url, as: .pinned)
    case .back: backToList(from: key)
    case .path:
      switch key.kind {
      case .pullRequest, .commit:
        if (try? openDiff(key)) == nil { SystemBeep.ring() }
      case .workingTree, .staged, .allChanges:
        let single = ScmBodyRules.singleKey(of: key, in: scm.changes)
        let target: EditorSession.DiffReturn =
          shownScmList.map(EditorSession.DiffReturn.fixed)
          ?? .dynamic(keeping: returnList(of: single))
        if (try? openDiff(single, returnTo: target)) == nil { SystemBeep.ring() }
      }
    case .stageFile:
      if let file = scm.changes.file(in: .changes, path: key.path), !file.isConflicted,
        file.canStage
      {
        scm.stage([file.row])
      }
    case .unstageFile:
      if let file = scm.changes.file(in: .staged, path: key.path) {
        scm.unstage([file.row])
      }
    case .discardFile:
      if let file = scm.changes.file(in: .changes, path: key.path), file.canDiscard {
        confirmDiscard([file])
      }
    case .toggle: break
    }
  }

  private func backToList(from key: EditorDiff.Key) {
    guard let session = group?.editor else { return }
    let slot = key.kind.slot
    guard let id = session.pinnedReturnList(in: slot) ?? returnList(of: key) else {
      return session.closeDiff(in: slot)
    }
    switch id {
    case .allChanges, .section:
      guard (try? showScmList(id)) != nil else { return SystemBeep.ring() }
      revealListRow(id)
    case .pullRequestOverview(let state):
      guard (try? showPullRequestOverviewList(of: state)) != nil else { return SystemBeep.ring() }
      revealListRow(id)
    case .commit(let oid, let origin):
      guard (try? showCommitList(oid: oid, origin: origin)) != nil else { return SystemBeep.ring() }
      revealListRow(id)
    }
  }

  func toggleViewed(_ key: EditorDiff.Key) {
    guard case .pullRequest(let state) = key.kind else { return }
    state.setViewed(!state.isViewed(key.path), paths: [key.path])
  }

  func handleViewedKey(_ event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
    guard flags.isEmpty, event.charactersIgnoringModifiers == "v",
      group?.editor.screen == .pullRequest, let diff = self.diff,
      headerFacts(diff.id, diff, .single).header.viewed != nil, let place = viewedKeyPlace()
    else { return false }
    guard !event.isARepeat else { return true }
    if place == .body { diffList?.stack.userDidInput() }
    if place == .list, !alignBodyWithListSelection() {
      SystemBeep.ring()
      return true
    }
    if let diff = self.diff { toggleViewed(diff.id) }
    return true
  }

  func handleCommentKey(_ event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
    guard flags.isEmpty, event.charactersIgnoringModifiers == "c",
      group?.editor.screen == .pullRequest, let diffList, let diff = diffList.keyDiff,
      let comments = diff.comments, !focusTakesTyping,
      window?.firstResponder === diffList.stack.responder,
      diffList.stack.isBodyPrimary,
      let surface = diffList.stack.keySurface,
      surface === diff.newSurface || surface === diff.oldSurface
    else { return false }
    guard !event.isARepeat else { return true }
    diffList.stack.userDidInput()
    guard let range = commentRange(diff, on: surface), comments.openDraft(range) else {
      SystemBeep.ring()
      return true
    }
    swallowedRepeat = "c"
    return true
  }

  private func commentRange(_ diff: EditorDiff, on surface: any TextSurface) -> DiffLineRange? {
    let version: DiffRows.Version = surface === diff.oldSurface ? .old : .new
    guard
      let text = version == .old ? diff.old?.text : diff.document?.text ?? diff.newRevision?.text
    else { return nil }
    let selection = surface.selectedRange
    let first = text.row(containing: selection.location)
    var last = text.row(containing: NSMaxRange(selection))
    if selection.length > 0, last > first, text.lineStart(last) == NSMaxRange(selection) {
      last -= 1
    }
    return DiffLineRange(
      start: DiffLine(version: version, line: first), end: DiffLine(version: version, line: last))
  }

  private enum ViewedKeyPlace {
    case body
    case list
  }

  private func viewedKeyPlace() -> ViewedKeyPlace? {
    guard !focusTakesTyping, let responder = window?.firstResponder as? NSView else { return nil }
    if responder === self, !focusIsInSidebar { return .body }
    if responder === diffList?.stack.responder { return .body }
    if responder.isDescendant(of: pullRequestList) { return .list }
    return nil
  }

  private func alignBodyWithListSelection() -> Bool {
    guard case .file(let path)? = pullRequest.selection, diff?.id.path != path else { return true }
    pullRequest.openSelection(.browse)
    return diff?.id.path == path
  }
}
