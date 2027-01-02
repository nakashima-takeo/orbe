import AppKit
import OrbeEditorCore

extension EditorPaneView {
  static func scmList(_ scm: ScmPanel) -> RowList<ScmListSource> {
    RowList(source: ScmListSource(panel: scm), rowHeight: Theme.Layout.editorRow)
  }

  func wireSourceControl() {
    faceHost.rootView = faceRoot()
    scm.onOpenRow = { [weak self] id, opening in self?.openScmRow(id, opening) }
    scm.onChangesDidApply = { [weak self] previous, emptied in
      self?.changesDidApply(previous: previous, emptied: emptied)
    }
    scm.onDiscard = { [weak self] files in self?.confirmDiscard(files) }
    scm.menu = { [weak self] id in self?.changesRowMenu(id) }
    scm.onListStateChange = { [weak self] in self?.reconcileWithLists() }
    scm.onSelectTab = { [weak self] tab in self?.selectScmTab(tab) }
    scm.onGraphDidRead = { [weak self] in self?.graphDidRead() }
    scm.onHeadDidMove = { [weak self] in self?.reconcileWithLists() }
    scm.onSelectUnpushedCommit = { [weak self] oid in self?.openUnpushedCommit(oid) }
    scm.commitTree.onOpenCommit = { [weak self] oid, opening in
      self?.openCommitList(oid: oid, origin: .changes, opening: opening)
    }
    scm.commitTree.onOpenFile = { [weak self] oid, file, opening in
      self?.openCommitFile(oid: oid, file: file, origin: .changes, opening: opening)
    }
    scm.commitTree.menu = { [weak self] commit in self?.commitMenu(commit, origin: .changes) }
    scm.commitTree.onShowMore = { [weak self] in self?.scm.showMoreCommits() }
    scm.autoFetchEnabled = { [weak self] in self?.settings()[SettingKeys.scmAutoFetch] ?? false }
    commitPopup.language = { [weak self] in self?.localization.language ?? .systemDefault }
    commitPopup.menuDidClose = { [weak self] dismissal in self?.containerDidClose(dismissal) }
  }

  func selectScmTab(_ tab: ScmPanel.Tab) {
    guard let session = faces?.editor else { return }
    session.selectDiffMode(tab == .graph ? .commits : .primary, on: .changes)
  }

  private func changesDidApply(previous: ScmChanges?, emptied: Bool) {
    if emptied { faces?.editor.closeDiff(in: .changes) }
    if let previous { followChanges(from: previous) }
    reconcileWithLists()
    refreshCurrentItem()
  }

  private func followChanges(from previous: ScmChanges) {
    guard let session = faces?.editor else { return }
    let changes = scm.changes
    if let held = session.heldDiffList(in: .changes) {
      if previous.fileSetKey(for: held.id) != changes.fileSetKey(for: held.id) {
        if diffList === held.list {
          held.list.setFiles(ScmBodyRules.files(of: held.id, root: scm.root, in: changes))
        } else {
          changesListPendingSync = held.list
        }
      }
      held.list.redrawLead()
    }
    let target: EditorSession.DiffReturn =
      session.pinnedReturnList(in: .changes).map(EditorSession.DiffReturn.fixed)
      ?? .dynamic(keeping: session.heldDiffList(in: .changes)?.id)
    guard let key = session.diff(in: .changes)?.id,
      let next = ScmBodyRules.follow(key, from: previous, to: changes),
      (try? session.openDiff(next, returnTo: target, activatesMode: false)) != nil
    else { return }
    if let row = ScmBodyRules.row(of: next, in: changes) { scm.select(row, reveals: false) }
  }

  func settingsDidChange() {
    scm.decideAutoFetch()
  }

  var showsSourceControl: Bool { sidebar.isOpen && shell.panel == .sourceControl }

  var focusIsInSourceControl: Bool {
    showsSourceControl
      && (scm.isFilterFocused
        || focusIsInSidebar && (scm.isListFocused || heldListFocus == .changes))
  }

  func openScmRow(_ id: ScmRowID, _ opening: ScmPanel.Opening) {
    guard let faces else { return }
    do {
      switch id {
      case .allChanges:
        try showScmList(.allChanges)
      case .section(let section):
        try showScmList(.section(section))
      case .file(let section, let path):
        let key = EditorDiff.Key(root: scm.root, path: path, kind: section.diffKind)
        try faces.editor.openDiff(key, returnTo: .dynamic(keeping: returnList(of: key)))
      }
    } catch {
      SystemBeep.ring()
      return
    }
    diffAwaitingRow = nil
    faces.editor.selectScreen(.changes)
    focusBodyIfAsked(opening)
  }

  func openScmDiff(_ key: EditorDiff.Key, _ opening: ScmPanel.Opening) {
    guard let faces else { return }
    do {
      try openDiff(key)
    } catch {
      SystemBeep.ring()
      return
    }
    faces.editor.selectScreen(key.kind.screen)
    focusBodyIfAsked(opening)
  }

  func openScmList(_ id: DiffListID, _ opening: ScmPanel.Opening) {
    guard let faces else { return }
    do {
      try showScmList(id)
    } catch {
      SystemBeep.ring()
      return
    }
    revealListRow(id)
    faces.editor.selectScreen(id.screen)
    focusBodyIfAsked(opening)
  }

  var shownDiffList: DiffListID? {
    guard let session = faces?.editor, session.diff(on: session.screen) == nil else { return nil }
    return session.heldDiffList(on: session.screen)?.id
  }

  var shownScmList: DiffListID? {
    shownDiffList.flatMap { $0.slot == .changes ? $0 : nil }
  }

  func focusBodyIfAsked(_ opening: ScmPanel.Opening) {
    guard opening.focusesText else { return }
    layoutSubtreeIfNeeded()
    focusEditor()
  }

  func confirmDiscard(_ files: [ScmChanges.File]) {
    let scm = self.scm
    let content = ScmDiscardGate.content(files)
    guard ScmDiscardGate.needsConfirmation(files) else {
      scm.discard(content)
      return
    }
    confirm.show(ScmDiscardGate.confirmation(files, language: localization.language)) {
      scm.discard(content)
    }
  }

  func handleSourceControlKey(_ event: NSEvent) -> Bool {
    guard focusIsInSourceControl, scm.isListFocused else { return false }
    let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
    guard flags == [.command], event.specialKey == .upArrow else { return false }
    commitPopup.open()
    return true
  }
}
