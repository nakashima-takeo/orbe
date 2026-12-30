import AppKit
import OrbeEditorCore

extension WindowController: ControlScreen {
  func controlOpenFile(tabId: Int, path: String) -> Result<Any, ControlError> {
    guard let tab = store.listedTab(id: tabId), let wsIndex = store.workspaceIndex(of: tab) else {
      return .failure(ControlError(code: -32004, message: "tab not found"))
    }
    let location = session.effectiveLocation(of: tab)
    let url = Self.controlURL(path, cwd: location.cwd)
    do {
      try openInControlEditor(for: tab, in: workspaces[wsIndex], location: location, file: url)
    } catch EditorDocumentError.notUTF8 {
      return .failure(ControlError(code: -32000, message: "not UTF-8: \(url.path)"))
    } catch EditorSurfaceError.noMetalDevice {
      return .failure(ControlError(code: -32000, message: "no Metal device: \(url.path)"))
    } catch {
      return .failure(ControlError(code: -32000, message: "cannot read: \(url.path)"))
    }
    return .success(["ok": true])
  }

  func controlOpenDiff(tabId: Int, path: String, kind: EditorDiff.Kind) -> Result<Any, ControlError>
  {
    guard !path.utf8.contains(0) else {
      return .failure(ControlError(code: -32602, message: "invalid path: must not contain NUL"))
    }
    guard let tab = store.listedTab(id: tabId), let wsIndex = store.workspaceIndex(of: tab) else {
      return .failure(ControlError(code: -32004, message: "tab not found"))
    }
    let location = session.effectiveLocation(of: tab)
    let url = Self.controlURL(path, cwd: location.cwd).standardizedFileURL
    let directory = GitWorktreeRoot.normalizedPath(
      evenIfMissing: url.deletingLastPathComponent().path)
    guard let root = GitWorktreeRoot.locate(cwd: directory),
      let relative = Self.worktreeRelativePath(
        directory: directory, root: root, lastComponent: (url.path as NSString).lastPathComponent)
    else {
      return .failure(ControlError(code: -32000, message: "not in a git worktree: \(url.path)"))
    }
    guard root == location.groupKey else {
      return .failure(ControlError(code: -32000, message: "not in the tab's worktree: \(url.path)"))
    }
    guard GitWorktreeRoot.isValidWorktreeRelativePath(relative) else {
      return .failure(ControlError(code: -32602, message: "invalid path: \(relative)"))
    }
    let diffKey = EditorDiff.Key(root: root, path: relative, kind: kind)
    do {
      try openInControlEditor(for: tab, in: workspaces[wsIndex], location: location, diff: diffKey)
    } catch {
      return .failure(ControlError(code: -32000, message: "no Metal device: \(url.path)"))
    }
    return .success(["ok": true])
  }

  static func worktreeRelativePath(
    directory: String, root: String, lastComponent: String
  ) -> String? {
    guard directory.utf8.first == UInt8(ascii: "/"), root.utf8.first == UInt8(ascii: "/")
    else { return nil }
    let rootParts = root.unicodeScalars.split(separator: "/").map(String.init)
    let dirParts = directory.unicodeScalars.split(separator: "/").map(String.init)
    guard !rootParts.isEmpty, dirParts.count >= rootParts.count,
      zip(dirParts, rootParts).allSatisfy(==)
    else { return nil }
    return (Array(dirParts[rootParts.count...]) + [lastComponent]).joined(separator: "/")
  }

  private static func controlURL(_ path: String, cwd: String) -> URL {
    let expanded = (path as NSString).expandingTildeInPath
    return expanded.hasPrefix("/")
      ? URL(fileURLWithPath: expanded)
      : URL(fileURLWithPath: expanded, relativeTo: URL(fileURLWithPath: cwd, isDirectory: true))
  }

  private func openInControlEditor(
    for tab: WorkspaceTab, in workspace: Workspace, location: SessionController.EffectiveLocation,
    file url: URL
  ) throws {
    try openInControlEditor(
      for: tab, in: workspace, convergingGroup: location.needsGroupConvergence,
      prevalidate: {
        try prevalidateDormantOpenFile(
          url, for: tab, effectiveKey: location.groupKey, in: workspace)
      },
      open: { try $0.openFile(url) })
  }

  private func openInControlEditor(
    for tab: WorkspaceTab, in workspace: Workspace, location: SessionController.EffectiveLocation,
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
