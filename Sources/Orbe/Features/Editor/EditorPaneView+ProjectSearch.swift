import AppKit
import OrbeEditorCore

extension EditorPaneView {
  func wireProjectSearch() {
    projectSearch.documents = { [weak self] in self?.faces?.editor.heldDocuments ?? [] }
    projectSearch.onOpen = { [weak self] id, opening in self?.openProjectMatch(id, opening) }
    projectSearch.onGroundChange = { [weak self] in self?.pushFindGround() }
    projectSearch.onLeave = { [weak self] in self?.showExplorer() }
    projectSearch.menu = { [weak self] row in self?.searchResultMenu(row) }
  }

  func showExplorer() {
    filesPanel = .files
  }

  var showsSearchPanel: Bool { sidebar.isOpen && shell.panel == .search }

  var focusIsInSidebar: Bool {
    guard let responder = window?.firstResponder as? NSView else { return false }
    return responder.isDescendant(of: sideHost) || (heldListFocus != nil && responder === self)
  }

  var focusIsInSearchPanel: Bool {
    showsSearchPanel && focusIsInSidebar && projectSearch.focusedArea != nil
  }

  func projectSearchSeed() -> String? {
    guard let responder = window?.firstResponder as? NSView, !focusIsInSearchPanel else {
      return nil
    }
    if let document, responder === focusTarget {
      let selection = document.surface.selectedRange
      guard searchPlacedSelection?.isSelection(selection, in: document) != true else { return nil }
      return Self.singleLineText(of: selection, in: document)
    }
    if let rendered, responder === focusTarget {
      return rendered.selectedText.isEmpty ? nil : rendered.selectedText
    }
    if findField.isFocused, let needle = findField.model?.needle, !needle.isEmpty {
      return needle
    }
    return nil
  }

  func showProjectSearch(seed: String?) {
    commitMarkedText()
    showSearchPanel()
    if let seed { projectSearch.seed(seed) }
    projectSearch.requestFocus(.field)
    pushFindGround()
  }

  private func showSearchPanel() {
    filesPanel = .search
    faces?.editor.selectScreen(.files)
    sidebar.setOpen(true)
  }

  func searchResultURL(_ path: String) -> URL {
    URL(fileURLWithPath: projectSearch.root, isDirectory: true).appendingPathComponent(path)
  }

  func openProjectMatch(_ id: ProjectSearch.RowID, _ opening: ProjectSearch.Opening) {
    guard let faces else { return }
    let url = searchResultURL(id.path)
    let document: EditorDocument
    do {
      document = try faces.editor.open(
        url, as: opening.mode, form: .code, countsAsOpened: true)
    } catch {
      SystemBeep.ring()
      return
    }
    faces.editor.selectScreen(.files)
    tree.reveal(document.url)
    layoutSubtreeIfNeeded()
    projectSearch.documentDidShow(document)
    if let range = projectSearch.ground(for: document).current {
      searchPlacedSelection = SearchPlacedSelection(document: document, range: range)
      document.surface.selectedRange = range
      document.surface.reveal(range, policy: .center)
    }
    if opening.focusesText {
      window?.makeFirstResponder(faces.editor.documentStack(of: document).responder)
    }
    pushFindGround()
  }

  func updateEventMonitor() {
    let center = NotificationCenter.default
    center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
    center.removeObserver(self, name: NSApplication.didResignActiveNotification, object: nil)
    guard window != nil else {
      eventMonitor.map(NSEvent.removeMonitor)
      eventMonitor = nil
      return
    }
    center.addObserver(
      self, selector: #selector(windowDidResignKey), name: NSWindow.didResignKeyNotification,
      object: window)
    center.addObserver(
      self, selector: #selector(appDidResignActive),
      name: NSApplication.didResignActiveNotification, object: nil)
    if eventMonitor == nil {
      eventMonitor = NSEvent.addLocalMonitorForEvents(
        matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
      ) { [weak self] event in
        guard let self, event.window === window else { return event }
        if event.type != .keyDown {
          isCyclingScreens = false
          pressWillArrive(event)
          return event
        }
        if keyRepeatIsSwallowed(event) { return nil }
        if !confirm.isShown, handleCycleKey(event) { return nil }
        isCyclingScreens = false
        guard !confirm.isShown else { return event }
        return handleStepKey(event) || handleViewedKey(event) || handleCommentKey(event)
          || handleDiffEscapeKey(event)
          ? nil : event
      }
    }
  }

  @objc private func windowDidResignKey() {
    isCyclingScreens = false
    clearHoveredLink()
  }

  @objc private func appDidResignActive() {
    clearHoveredLink()
  }

  func searchPlacedSelectionDidChange(in document: EditorDocument) {
    guard let placed = searchPlacedSelection, placed.document === document,
      !placed.isSelection(document.surface.selectedRange, in: document)
    else { return }
    searchPlacedSelection = nil
  }

  func pressWillArrive(_ event: NSEvent) {
    if itemList.isOpen, !isPeeking, !pressIsOnItemList(event) { itemList.close(.outsidePress) }
    if popup.isOpen, !isPeeking, !pressIsOnDock(event) { popup.close(.outsidePress) }
    if !press(event, isIn: searchResults) { projectSearch.navigation.drop() }
    if !press(event, isIn: scmList) { scm.navigation.drop() }
    if !press(event, isIn: scmGraphList) { scm.commitTree.navigation.drop() }
    if !press(event, isIn: pullRequestList) { pullRequest.navigation.drop() }
    if !press(event, isIn: pullRequestCommitList) { pullRequest.commitTree.navigation.drop() }
  }

  private func press(_ event: NSEvent, isIn list: NSView) -> Bool {
    guard let view = window?.contentView?.hitTest(event.locationInWindow) else { return false }
    return view.isDescendant(of: list)
  }

  func handleStepKey(_ event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
    guard event.specialKey == .f4, flags.isSubset(of: [.shift]), focusIsInside,
      projectSearch.step(forward: flags.isEmpty)
    else { return false }
    showSearchPanel()
    return true
  }

  func handleDiffEscapeKey(_ event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
    guard event.keyCode == 53, flags.isEmpty, focusIsInside, !confirm.isShown,
      (window?.firstResponder as? NSTextInputClient)?.hasMarkedText() != true,
      !popup.isOpen, !itemList.isOpen, !scm.isFilterFocused,
      let diffList, diffList.lineSelection != nil
    else { return false }
    guard !event.isARepeat else { return true }
    diffList.stack.userDidInput()
    diffList.clearLineSelection()
    swallowedRepeat = "\u{1b}"
    return true
  }

  func handleProjectSearchKey(_ event: NSEvent) -> Bool {
    guard focusIsInSearchPanel else { return false }
    let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
    if flags == [.command, .option] {
      switch event.charactersIgnoringModifiers?.lowercased() {
      case "c": projectSearch.toggle(.matchCase)
      case "w": projectSearch.toggle(.wholeWord)
      case "r": projectSearch.toggle(.regex)
      default: return false
      }
      return true
    }
    guard flags == [.command] else { return false }
    switch event.specialKey {
    case .downArrow:
      if projectSearch.focusedArea == .field { projectSearch.focusResults() }
      return true
    case .upArrow:
      if projectSearch.focusedArea == .results { _ = projectSearch.returnToFieldIfAtTop() }
      return true
    default:
      return false
    }
  }
}

struct SearchPlacedSelection {
  weak var document: EditorDocument?
  let range: NSRange

  func isSelection(_ range: NSRange, in document: EditorDocument) -> Bool {
    self.document === document && self.range == range
  }
}
