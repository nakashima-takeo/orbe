import AppKit

extension EditorPaneView {

  func changesRowMenu(_ id: ScmRowID) -> NSMenu? {
    switch id {
    case .allChanges:
      return nil
    case .section(let section):
      let menu = sectionMenu(section)
      return menu.items.isEmpty ? nil : menu
    case .file(let section, let path):
      return scm.changes.file(in: section, path: path).map { changedFileMenu($0, in: section) }
    }
  }

  private func changedFileMenu(_ file: ScmChanges.File, in section: ScmSection) -> NSMenu {
    let path = file.path
    let url = EditorDiff.Key(root: scm.root, path: path, kind: section.diffKind).url
    let isUnstaged = section == .changes
    return ActionMenu.make([
      (isUnstaged ? stageFileItems(path) : unstageFileItems(path))
        + openFileItems(url) + enterExistingReferenceItems(FileReference(url: url))
        + revealItems(url),
      copyPathItems(url, relative: path),
      isUnstaged ? gitIgnoreItems(file) + discardFileItems(path) : [],
    ])
  }

  private func sectionMenu(_ section: ScmSection) -> NSMenu {
    switch section {
    case .staged:
      ActionMenu.make([
        bulkItems(.editorScmUnstageAll, \.staged) { $0.scm.unstage($1.map(\.row)) }
      ])
    case .changes:
      ActionMenu.make([
        bulkItems(.editorScmStageAll, \.committable) { $0.scm.stage($1.map(\.row)) },
        discardAllItems(),
      ])
    }
  }

  private func discardAllItems() -> [ActionMenu.Item] {
    let seen = scm.changes.discardable
    return bulkItems(.editorScmDiscardAll, \.discardable) { pane, files in
      let before = Dictionary(seen.map { ($0.path, $0) }, uniquingKeysWith: { $1 })
      let unchanged = files.filter { before[$0.path] == $0 }
      guard !unchanged.isEmpty else { return SystemBeep.ring() }
      pane.confirmDiscard(unchanged)
    }
  }

  private func bulkItems(
    _ title: L10nKey, _ files: KeyPath<ScmChanges, [ScmChanges.File]>,
    _ action: @escaping (EditorPaneView, [ScmChanges.File]) -> Void
  ) -> [ActionMenu.Item] {
    let seen = scm.changes[keyPath: files]
    guard !seen.isEmpty else { return [] }
    return [
      scmItem(titled: L10n.string(title, localization.language)) { pane in
        let paths = Set(seen.map(\.path))
        let targets = pane.scm.changes[keyPath: files].filter { paths.contains($0.path) }
        guard !targets.isEmpty else { return SystemBeep.ring() }
        action(pane, targets)
      }
    ]
  }

  private func gitIgnoreItems(_ file: ScmChanges.File) -> [ActionMenu.Item] {
    guard file.badge == .untracked, let line = GitIgnoreFile.line(for: file.path) else {
      return []
    }
    return [
      scmItem(titled: L10n.string(.editorMenuAddToGitignore, localization.language)) { pane in
        let scm = pane.scm
        guard scm.changes.file(in: .changes, path: file.path)?.badge == .untracked,
          (try? RootFiles.shared(for: scm.root).appendToGitIgnore(line)) != nil
        else { return SystemBeep.ring() }
      }
    ]
  }

  func commitMenu(_ commit: CommitSummary, origin: CommitOrigin) -> NSMenu {
    let oid = commit.oid
    let repo =
      switch origin {
      case .changes: scm.liveFiles?.repo
      case .pullRequest(let state): state.repo
      }
    return ActionMenu.make([
      openCommitItems(commit, origin: origin) + [
        item(.editorMenuCopyHash) { _ in AppPasteboard.copy(oid) },
        item(.editorMenuCopyMessage) { _ in
          guard let repo else { return SystemBeep.ring() }
          repo.commitMessage(oid) { message in
            guard let message else { return SystemBeep.ring() }
            AppPasteboard.copy(message)
          }
        },
      ],
      undoCommitItems(commit, origin: origin),
    ])
  }

  func unpushedCommitMenu(at point: NSPoint) -> NSMenu? {
    let commits = scm.unpushedCommits
    guard scm.tab == .changes, let index = scm.unpushedRows.index(at: point),
      commits.indices.contains(index),
      let commit = scm.unpushedCommitSummary(of: commits[index].oid)
    else { return nil }
    let menu = commitMenu(commit, origin: .changes)
    unpushedMenuMark.attach(commit.oid, to: menu)
    return menu
  }

  private func openCommitItems(_ commit: CommitSummary, origin: CommitOrigin)
    -> [ActionMenu.Item]
  {
    let oid = commit.oid
    switch origin {
    case .pullRequest(let state):
      return openOnGitHubItems(state.key.id.repo.commitURL(oid))
    case .changes:
      let scm = self.scm
      guard !commit.isUnpushed, !scm.gitHubRemotes.isEmpty else { return [] }
      return [
        item(.editorPrOpenOnGitHub) { pane in
          scm.gitHubRepository(of: oid) { [weak pane] repository in
            guard let url = repository?.commitURL(oid) else { return SystemBeep.ring() }
            pane?.onOpenURL(url)
          }
        }
      ]
    }
  }

  private func undoCommitItems(_ commit: CommitSummary, origin: CommitOrigin)
    -> [ActionMenu.Item]
  {
    guard origin == .changes, commit.isUnpushed, scm.commitState.canUndo else { return [] }
    let snapshot = scm.commitSnapshot()
    guard snapshot.seen.head == .at(commit.oid, undone: 0) else { return [] }
    return [
      scmItem(titled: L10n.string(.editorScmUndo, localization.language)) { _ in
        snapshot.undoLastCommit()
      }
    ]
  }

  func branchMenu() -> NSMenu? {
    guard let name = scm.branch?.name else { return nil }
    return ActionMenu.make([
      [item(.editorMenuCopyBranchName) { _ in AppPasteboard.copy(name) }]
    ])
  }

  func stageFileItems(_ path: String) -> [ActionMenu.Item] {
    guard let file = scm.changes.file(in: .changes, path: path), file.canStage else { return [] }
    let applies: (ScmChanges.File) -> Bool = {
      $0.canStage && $0.isConflicted == file.isConflicted
    }
    return [fileItem(.stage, path, in: .changes, where: applies) { $0.scm.stage([$1.row]) }]
  }

  func unstageFileItems(_ path: String) -> [ActionMenu.Item] {
    guard scm.changes.file(in: .staged, path: path) != nil else { return [] }
    return [fileItem(.unstage, path, in: .staged) { $0.scm.unstage([$1.row]) }]
  }

  func discardFileItems(_ path: String) -> [ActionMenu.Item] {
    guard let file = scm.changes.file(in: .changes, path: path), file.canDiscard else { return [] }
    let isUnchanged: (ScmChanges.File) -> Bool = { $0 == file }
    return [fileItem(.discard, path, in: .changes, where: isUnchanged) { $0.confirmDiscard([$1]) }]
  }

  private func fileItem(
    _ operation: DiffStageAction.Operation, _ path: String, in section: ScmSection,
    where applies: @escaping (ScmChanges.File) -> Bool = { _ in true },
    _ action: @escaping (EditorPaneView, ScmChanges.File) -> Void
  ) -> ActionMenu.Item {
    scmItem(titled: L10n.string(operation.scmKind.title, localization.language)) { pane in
      guard let file = pane.scm.changes.file(in: section, path: path), applies(file) else {
        return SystemBeep.ring()
      }
      action(pane, file)
    }
  }
}
