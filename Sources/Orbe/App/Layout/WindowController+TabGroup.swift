import AppKit

extension WindowController {
  func leadingTab(ofKey key: String, in ws: Workspace, excluding: WorkspaceTab? = nil)
    -> WorkspaceTab?
  {
    store.allTabs(in: ws).first { $0 !== excluding && $0.groupKey == key }
  }

  func group(forKey key: String, in ws: Workspace, excluding: WorkspaceTab? = nil) -> TabGroup? {
    leadingTab(ofKey: key, in: ws, excluding: excluding)?.group
  }

  func group(for cwd: String, in ws: Workspace) -> TabGroup {
    let key = GitWorktreeRoot.root(of: cwd)
    return group(forKey: key, in: ws) ?? makeGroup(key: key)
  }

  func makeGroup(key: String, state: EditorState? = nil) -> TabGroup {
    let group = TabGroup(key: key, state: state, editorSurfaces: editorSurfaces)
    group.onEditorChange = { [weak self] in
      self?.refreshChrome()
      self?.scheduleSave()
    }
    group.onWindowCommand = { [weak self] command in self?.handleWindowCommand(command) }
    group.onEnterReference = { [weak self] reference in self?.enterReference(reference) }
    group.onOpenTab = { [weak self] directory in
      guard let self else { return }
      openTab(workspaceIndex: activeWorkspace, cwd: directory.path)
    }
    group.onRename = { [weak self] move in self?.rename(move) ?? false }
    group.onMoveToTrash = { [weak self] url in self?.moveToTrash(url) }
    group.onLocationChange = { [weak self] in self?.refreshChrome() }
    group.view.configure(
      translucency: chromeTranslucency, localization: localization, fontResolver: fontResolver,
      sidebar: editorSidebar)
    group.view.editor.settings = { [weak self, weak group] in
      guard let self else { return EffectiveSettings(SettingsLayer()) }
      let workspace = workspaces.first { [store] ws in
        store.allTabs(in: ws).contains { $0.group === group }
      }
      return settingsStore.effective(override: workspace?.settingsOverride)
    }
    return group
  }

  func moveToGroup(_ tab: WorkspaceTab, key: String) {
    guard let ws = store.workspaceIndex(of: tab).map({ workspaces[$0] }) else { return }
    let old = tab.group
    let dest = group(forKey: key, in: ws, excluding: tab)
    if store.allTabs(in: ws).contains(where: { $0 !== tab && $0.group === old }) {
      tab.group = dest ?? makeGroup(key: key)
    } else if let dest {
      dest.absorb(old)
      tab.group = dest
    } else {
      old.rekey(key)
    }
  }

  func reconcileContent() {
    reconcileTabFaces()
    let selected = current.selectedTab
    var wanted: [NSView] = []
    for group in store.groups(in: current) where !group.view.tabFaces.isEmpty {
      let view = group.view
      view.isHidden = group !== selected?.group
      if group === selected?.group, let face = selected?.tabFace { view.show(face: face) }
      view.show(facesMode(of: group), animated: false)
      if group === selected?.group { group.materialize() }
      if view.superview !== model.content {
        fitToContent(view)
        model.content.addSubview(view)
      }
      wanted.append(view)
    }
    for sub in model.content.subviews where !wanted.contains(where: { $0 === sub }) {
      (sub as? GroupFacesView)?.show(.tab, animated: false)
      sub.removeFromSuperview()
    }
    let empty = current.selection == .empty
    if model.contentIsEmpty != empty { model.contentIsEmpty = empty }
  }

  func reconcileTabFaces() {
    var placements: [(group: TabGroup, faces: [GroupFacesView.TabFace])] = []
    for ws in workspaces {
      let tabs = store.allTabs(in: ws)
      for group in store.groups(in: ws) {
        let shown = tabs.filter { $0.group === group && ($0.isTerminal || $0.activated) }
        placements.append((group, shown.compactMap(\.tabFace)))
      }
    }
    for (group, faces) in placements {
      for face in group.view.tabFaces where !faces.contains(where: { $0.isSame(as: face) }) {
        group.view.remove(face: face)
      }
    }
    for (group, faces) in placements {
      let missing = faces.filter { face in
        !group.view.tabFaces.contains { $0.isSame(as: face) }
      }
      guard !missing.isEmpty else { continue }
      fitToContent(group.view)
      missing.forEach(group.view.add(face:))
    }
  }

  func fitToContent(_ view: GroupFacesView) {
    view.autoresizingMask = [.width, .height]
    if view.frame != model.content.bounds { view.frame = model.content.bounds }
    view.layoutSubtreeIfNeeded()
  }
}
