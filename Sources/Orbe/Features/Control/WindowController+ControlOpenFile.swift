import AppKit
import OrbeEditorCore

extension WindowController {
  struct ControlTabLocation {
    let cwd: String
    let groupKey: String
    let needsGroupConvergence: Bool
  }

  func resolveControlLocation(for tab: WorkspaceTab) -> ControlTabLocation {
    guard !isTerminatingHarness, let body = tab.harnessBody, case .dormant = body.binding else {
      return ControlTabLocation(
        cwd: tab.cwd, groupKey: tab.group.key, needsGroupConvergence: false)
    }
    let savedCwd: String? = MainActor.assumeIsolated {
      try? harnessConversationStore.loadConversation(id: body.conversationId.uuidString).cwd
    }
    guard let savedCwd, savedCwd != tab.cwd else {
      return ControlTabLocation(
        cwd: tab.cwd, groupKey: tab.group.key, needsGroupConvergence: false)
    }
    let effectiveKey = GitWorktreeRoot.root(of: savedCwd)
    return ControlTabLocation(
      cwd: savedCwd, groupKey: effectiveKey, needsGroupConvergence: effectiveKey != tab.group.key)
  }

  func openInControlEditor(
    for tab: WorkspaceTab, in workspace: Workspace, location: ControlTabLocation, file url: URL
  ) throws {
    try openInControlEditor(
      for: tab, in: workspace, convergingGroup: location.needsGroupConvergence,
      prevalidate: {
        try prevalidateDormantOpenFile(
          url, for: tab, effectiveKey: location.groupKey, in: workspace)
      },
      open: { try $0.openFile(url) })
  }

  func openInControlEditor(
    for tab: WorkspaceTab, in workspace: Workspace, location: ControlTabLocation,
    diff key: EditorDiff.Key
  ) throws {
    try openInControlEditor(
      for: tab, in: workspace, convergingGroup: location.needsGroupConvergence,
      prevalidate: {
        try prevalidateDormantOpenDiff(
          key, for: tab, effectiveKey: location.groupKey, in: workspace)
      },
      open: { try $0.openDiff(key) })
  }

  private func openInControlEditor(
    for tab: WorkspaceTab,
    in workspace: Workspace,
    convergingGroup: Bool,
    prevalidate: () throws -> Void,
    open: (GroupFaces) throws -> Void
  ) throws {
    if convergingGroup {
      try prevalidate()
      session.wakeTab(tab, in: workspace)
    }
    do {
      try open(faces(of: tab.group))
    } catch {
      if convergingGroup {
        if statusModel.editingIndex != nil, workspace === current { endTabRename() }
        reconcileContent()
        refreshChrome()
      }
      throw error
    }
    showInEditor(tab)
    focusSelection()
  }

  private func prevalidateDormantOpenFile(
    _ url: URL, for tab: WorkspaceTab, effectiveKey: String, in workspace: Workspace
  ) throws {
    let resolved = url.resolvingSymlinksInPath()
    let dest = session.group(forKey: effectiveKey, in: workspace, excluding: tab).map(faces(of:))
    let hasSibling = store.allTabs(in: workspace).contains { $0 !== tab && $0.group === tab.group }
    try MainActor.assumeIsolated {
      if dest?.editor.heldDocuments.contains(where: { $0.url == resolved }) == true
        || (!hasSibling && faces(of: tab.group).editor.document(at: resolved) != nil)
      {
        return
      }
      _ = try EditorDocument.read(resolved)
      guard editorSurfaces.make() != nil, editorSurfaces.makeStack(.document) != nil else {
        throw EditorSurfaceError.noMetalDevice
      }
    }
  }

  private func prevalidateDormantOpenDiff(
    _ key: EditorDiff.Key, for tab: WorkspaceTab, effectiveKey: String, in workspace: Workspace
  ) throws {
    let dest = session.group(forKey: effectiveKey, in: workspace, excluding: tab).map(faces(of:))
    try MainActor.assumeIsolated {
      if dest?.editor.diff(in: key.kind.slot)?.id == key { return }
      guard editorSurfaces.makeStack(.thumbs) != nil,
        editorSurfaces.make() != nil,
        editorSurfaces.makeStack(.document) != nil
      else {
        throw EditorSurfaceError.noMetalDevice
      }
    }
  }
}
