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
    return group(forKey: key, in: ws) ?? TabGroup(key: key)
  }

  func faces(of group: TabGroup) -> GroupFaces {
    if let faces = groupFaces[ObjectIdentifier(group)] { return faces }
    assert(
      workspaces.contains { store.groups(in: $0).contains { $0 === group } },
      "面を作るのは store にある連だけ")
    let faces = makeFaces(of: group)
    groupFaces[ObjectIdentifier(group)] = faces
    return faces
  }

  func releaseFacesOfRemovedGroups() {
    let kept = Set(workspaces.flatMap(store.groups(in:)).map(ObjectIdentifier.init))
    groupFaces = groupFaces.filter { kept.contains($0.key) }
  }

  private func makeFaces(of group: TabGroup) -> GroupFaces {
    let faces = GroupFaces(group: group, editorSurfaces: editorSurfaces)
    faces.onEditorChange = { [weak self] in
      self?.refreshChrome()
      self?.scheduleSave()
    }
    faces.onWindowCommand = { [weak self] command in self?.handleWindowCommand(command) }
    faces.onEnterReference = { [weak self] reference in self?.enterReference(reference) }
    faces.onOpenTab = { [weak self] directory in
      guard let self else { return }
      openTab(workspaceIndex: activeWorkspace, cwd: directory.path)
    }
    faces.onRename = { [weak self] move in self?.rename(move) ?? false }
    faces.onMoveToTrash = { [weak self] url in self?.moveToTrash(url) }
    faces.onLocationChange = { [weak self] in self?.refreshChrome() }
    faces.view.configure(
      translucency: chromeTranslucency, localization: localization, fontResolver: fontResolver,
      sidebar: editorSidebar)
    faces.view.editor.settings = { [weak self, weak group] in
      guard let self else { return EffectiveSettings(SettingsLayer()) }
      let workspace = workspaces.first { [store] ws in
        store.allTabs(in: ws).contains { $0.group === group }
      }
      return settingsStore.effective(override: workspace?.settingsOverride)
    }
    return faces
  }

  func moveToGroup(_ tab: WorkspaceTab, key: String) {
    guard let ws = store.workspaceIndex(of: tab).map({ workspaces[$0] }) else { return }
    let old = tab.group
    let dest = group(forKey: key, in: ws, excluding: tab)
    if store.allTabs(in: ws).contains(where: { $0 !== tab && $0.group === old }) {
      tab.group = dest ?? TabGroup(key: key)
    } else if let dest {
      faces(of: dest).absorb(faces(of: old))
      tab.group = dest
    } else {
      faces(of: old).rekey(key)
    }
  }

  func reconcileContent() {
    reconcileTabFaces()
    let selected = current.selectedTab
    var wanted: [NSView] = []
    for group in store.groups(in: current) {
      let faces = faces(of: group)
      let view = faces.view
      guard !view.tabFaces.isEmpty else { continue }
      view.isHidden = group !== selected?.group
      if group === selected?.group, let face = selected.flatMap(tabFace(of:)) {
        view.show(face: face)
      }
      view.show(facesMode(of: group), animated: false)
      if group === selected?.group { faces.materialize() }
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
    var placements: [(view: GroupFacesView, tabFaces: [GroupFacesView.TabFace])] = []
    for ws in workspaces {
      let tabs = store.allTabs(in: ws)
      for group in store.groups(in: ws) {
        let shown = tabs.filter { $0.group === group && ($0.isTerminal || $0.activated) }
        placements.append((faces(of: group).view, shown.compactMap(tabFace(of:))))
      }
    }
    for (view, tabFaces) in placements {
      for face in view.tabFaces where !tabFaces.contains(where: { $0.isSame(as: face) }) {
        view.remove(face: face)
      }
    }
    for (view, tabFaces) in placements {
      let missing = tabFaces.filter { face in
        !view.tabFaces.contains { $0.isSame(as: face) }
      }
      guard !missing.isEmpty else { continue }
      fitToContent(view)
      missing.forEach(view.add(face:))
    }
  }

  private func fitToContent(_ view: GroupFacesView) {
    view.autoresizingMask = [.width, .height]
    if view.frame != model.content.bounds { view.frame = model.content.bounds }
    view.layoutSubtreeIfNeeded()
  }
}
