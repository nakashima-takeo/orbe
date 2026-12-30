import AppKit

extension WindowController {
  func overlayDidChange() {
    if model.overlay != .none {
      clearAllHoveredLinks(detaching: true)
    }
    MainActor.assumeIsolated {
      if model.overlay != .settingsPalette, model.overlay != .updateChanges,
        !harnessRuntime.adapterCoordinator.hasActiveOperations
      {
        pendingAdapterRetryTab = nil
      }
    }
    syncHarnessPopoverTracking()
    if model.overlay != .none {
      syncActiveHarnessFocus(firstResponder: nil)
    }
    syncExposedHarnessConfirmGuard()
  }

  func reconfirmFocusNextTick() {
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      if self.model.overlay == .none {
        self.focusSelection()
      } else {
        self.focusCurrentOverlay()
      }
    }
  }

  private func focusCurrentOverlay() {
    if model.overlay == .updateChanges {
      window.makeFirstResponder(nil)
    } else {
      model.focusCurrentOverlayField()
    }
  }

  func showFirstRunFlow() {
    if AppStatePersistence.load()?.preferredLanguage == nil {
      showLanguageSelect { [weak self] in
        self?.showOnboardingIfNeeded()
      }
    } else {
      showOnboardingIfNeeded()
    }
  }

  func showLanguageSelect(then continuation: @escaping () -> Void) {
    let m = LanguageSelectModel(current: localization.language)
    m.onConfirm = { [weak self] language in
      guard let self else { return }
      self.localization.language = language
      AppStatePersistence.update { $0.preferredLanguage = language.rawValue }
      self.onLanguageChanged?()
      self.refreshChrome()
      self.model.overlay = .none
      continuation()
      self.focusSelection()
      self.reconfirmFocusNextTick()
    }
    model.languageSelect = m
    model.overlay = .languageSelect
    m.focus()
    reconfirmFocusNextTick()
  }

  func showWorkspacePalette() {
    if model.overlay == .workspacePalette {
      model.workspacePalette?.focus()
      return
    }
    let p = WorkspacePaletteModel(localization: localization)
    p.onSwitch = { [weak self] i in
      self?.switchWorkspace(to: i)
      self?.dismissPalette()
    }
    p.onCreateFlow = { [weak self] name in
      self?.dismissPalette()
      self?.showWorkspaceCreate(name: name)
    }
    p.onRename = { [weak self] i, name in
      self?.renameWorkspace(i, to: name)
      self?.reloadPalette()
    }
    p.onSetDir = { [weak self] i, dir in
      self?.setWorkspaceDir(i, to: dir)
      self?.reloadPalette()
    }
    p.onClose = { [weak self] i in self?.closeWorkspace(i, origin: .gesture) }
    p.onDismiss = { [weak self] in self?.dismissPalette() }
    model.workspacePalette = p
    model.overlay = .workspacePalette
    reloadPalette(resetToActive: true)
  }

  func showWorkspaceCreate(name: String?) {
    let initialPath = (SessionStore.defaultNewWorkspaceRoot as NSString).abbreviatingWithTildeInPath
    let m = WorkspaceCreateModel(path: initialPath, name: name, localization: localization)
    m.onCreate = { [weak self] path, name in
      guard let self else { return }
      self.createWorkspace(name: name, rootPath: path)
      self.dismissPalette()
    }
    m.onClone = { url, dest, done in GitRepo.clone(url: url, dest: dest, completion: done) }
    m.onDismiss = { [weak self] in self?.showWorkspacePalette() }
    model.workspaceCreate = m
    model.overlay = .workspaceCreate
    m.focus()
    reconfirmFocusNextTick()
  }

  func reloadPalette(resetToActive: Bool = false) {
    let items = workspaces.enumerated().map { entry in
      WorkspacePaletteModel.Item(
        index: entry.offset, name: entry.element.name,
        isActive: entry.offset == activeWorkspace, dir: entry.element.rootPath,
        canSetDir: store.canChangeDir(entry.offset),
        canClose: store.removalBlocker(entry.offset) == nil,
        live: entry.element.paletteLiveState())
    }
    let origin = store.originWorkspaceIndex
    let order = workspaces.enumerated().sorted { a, b in
      let homeA = store.isHome(a.offset)
      if homeA != store.isHome(b.offset) { return homeA }
      if (a.offset == origin) != (b.offset == origin) { return a.offset == origin }
      let ta = a.element.lastUsedAt ?? .distantPast
      let tb = b.element.lastUsedAt ?? .distantPast
      if ta != tb { return ta > tb }
      return a.offset < b.offset
    }
    model.workspacePalette?.setItems(order.map { items[$0.offset] }, resetToActive: resetToActive)
    if model.overlay == .workspacePalette { reconfirmFocusNextTick() }
  }

  func refreshWorkspacePaletteLiveStates() {
    guard model.overlay == .workspacePalette else { return }
    model.workspacePalette?.updateLiveStates(workspaces.map { $0.paletteLiveState() })
  }

  func showHelp() {
    let m = HelpModel()
    m.onDismiss = { [weak self] in self?.dismissHelp() }
    model.help = m
    model.overlay = .help
    m.focus()
    reconfirmFocusNextTick()
  }

  func dismissHelp() {
    guard model.overlay == .help else { return }
    dismissPalette()
  }

  func dismissPalette() {
    model.overlay = .none
    focusSelection()
    reconfirmFocusNextTick()
  }

  func beginTabRename() {
    guard let tab = activeTab, let index = store.screen.selectedTabIndex(in: current) else {
      return
    }
    clearAllHoveredLinks(detaching: false)
    statusModel.editingIndex = index
    statusModel.editingText = tab.displayTitle(workspaceRoot: current.rootPath)
    statusModel.editingPlaceholder = tab.derivedTitle(workspaceRoot: current.rootPath)
    statusModel.onCommitRename = { [weak self, weak tab] name in
      guard let self else { return }
      let trimmed = name.trimmingCharacters(in: .whitespaces)
      tab?.explicitTitle = trimmed.isEmpty ? nil : trimmed
      self.refreshChrome()
      self.session.scheduleSave()
      self.endTabRename()
    }
    statusModel.onCancelRename = { [weak self] in self?.endTabRename() }
    statusModel.editFocusToken &+= 1
  }

  func endTabRename() {
    statusModel.editingIndex = nil
    if model.overlay == .none {
      focusSelection()
    } else {
      focusCurrentOverlay()
    }
  }

  func endTabRenameIfDetached() {
    guard let editing = statusModel.editingIndex,
      editing != store.screen.selectedTabIndex(in: current)
    else { return }
    endTabRename()
  }

  func clearAllHoveredLinks(detaching: Bool) {
    for case let view as GroupFacesView in model.content.subviews {
      view.clearAllHoveredLinks(detaching: detaching)
    }
    if let tab = activeTab {
      faces(of: tab.group).view.clearAllHoveredLinks(detaching: detaching)
    }
  }
}
