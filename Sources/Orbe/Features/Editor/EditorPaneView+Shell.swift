import AppKit
import OrbeEditorCore

extension EditorPaneView {
  func wireShell() {
    shell.open = { [weak self] url, mode in self?.open(url, as: mode) }
    shell.createFile = { [weak self] in
      guard let self else { return }
      beginNew(isDirectory: false, in: tree.selectedDirectory)
    }
    shell.createDirectory = { [weak self] in
      guard let self else { return }
      beginNew(isDirectory: true, in: tree.selectedDirectory)
    }
    shell.collapseAll = { [weak self] in self?.tree.collapseAll() }
    shell.closeDocument = { [weak self] url, frame in self?.closeFromTree(url, markFrame: frame) }
    shell.focusBody = { [weak self] in self?.focusEditor() }
    shell.selectScreen = { [weak self] screen in self?.switchScreen(screen) }
    shell.performFileAction = { [weak self] action in self?.performFileAction(action) }
    shell.toggleSidebar = { [weak self] in self?.toggleSidebar() }
    shell.inlineInputLostFocus = { [weak self] generation in
      self?.inlineInputLostFocus(generation: generation)
    }
    shell.inlineInputMayTakeFocus = { [weak self] in
      guard let self, let window else { return true }
      return window.firstResponder === window || window.firstResponder === self
    }
  }

  func wireTree() {
    tree.onCreated = { [weak self] url in self?.open(url, as: .pinned, form: .code) }
    tree.onRename = { [weak self] move in self?.group?.onRename?(move) ?? false }
    tree.onInputEnded = { [weak self] in self?.inlineInputDidEnd() }
  }

  func pathsDidMove(_ move: PathMove) {
    guard let move = move.relative(to: tree.root) else { return }
    tree.pathsDidMove(move)
    projectSearch.pathsDidMove(move)
  }

  func pathDidDisappear(_ url: URL) {
    guard let path = tree.relativePath(ofAbsolute: url.path) else { return }
    tree.pathDidDisappear(path)
  }

  enum FocusPlace {
    case list
    case body
  }

  var focusPlace: FocusPlace {
    focusIsInSourceControl || focusIsInPullRequest || heldListFocus != nil ? .list : .body
  }

  func switchScreen(_ screen: EditorScreen) {
    guard let group else { return }
    group.editor.selectScreen(screen)
    returnFocus(to: .list)
  }

  func returnFocus(to place: FocusPlace) {
    let screen = group?.editor.screen ?? .files
    if place == .list, sidebar.isOpen, screen != .files {
      if listHasFocus(screen) { return }
      if listState(of: screen) != .none {
        holdListFocus(for: screen)
        return
      }
    }
    layoutSubtreeIfNeeded()
    focusEditor()
  }

  private func holdListFocus(for screen: EditorScreen) {
    window?.makeFirstResponder(self)
    heldListFocus = screen
    advanceListFocusHold()
  }

  func advanceListFocusHold() {
    guard let screen = heldListFocus else { return }
    switch listState(of: screen) {
    case .rows:
      switch screen {
      case .changes: scm.requestListFocus()
      case .pullRequest: pullRequest.requestFocus()
      case .files: break
      }
    case .coming:
      break
    case .none:
      layoutSubtreeIfNeeded()
      focusEditor()
    }
  }

  func endListFocusHold() {
    guard let screen = heldListFocus else { return }
    heldListFocus = nil
    switch screen {
    case .changes: scm.cancelListFocusRequest()
    case .pullRequest: pullRequest.cancelFocusRequest()
    case .files: break
    }
  }

  private func listState(of screen: EditorScreen) -> EditorListState {
    switch screen {
    case .changes: scm.listState
    case .pullRequest: pullRequest.listState
    case .files: .none
    }
  }

  private func listHasFocus(_ screen: EditorScreen) -> Bool {
    guard focusIsInSidebar, heldListFocus == nil else { return false }
    switch screen {
    case .changes: return scm.isListFocused
    case .pullRequest: return pullRequest.isListFocused
    case .files: return false
    }
  }

  func toggleSidebar() {
    sidebar.setOpen(!sidebar.isOpen)
  }

  func open(
    _ url: URL, as mode: EditorSession.OpenMode, form: DocumentForm? = nil,
    at target: DocumentTarget? = nil
  ) {
    guard let group else { return }
    let document: EditorDocument
    do {
      document = try group.editor.open(url, as: mode, form: form, countsAsOpened: true)
    } catch {
      SystemBeep.ring()
      return
    }
    group.editor.selectScreen(.files)
    revealOpened(document, at: target)
  }

  func revealOpened(_ document: EditorDocument, at target: DocumentTarget?) {
    tree.reveal(document.url)
    switch target {
    case .pointed(let lines):
      group?.editor.setForm(.code, of: document.url)
      reveal(lines, in: document)
    case .suggested(let lines):
      reveal(lines, in: document)
    case .heading(let heading):
      group?.editor.setForm(.rendered, of: document.url)
      rendered?.reveal(heading: heading)
    case nil: break
    }
    focusEditor()
  }

  private func reveal(_ lines: UntrustedLink.LineTarget, in document: EditorDocument) {
    let range = Self.selectionRange(for: lines, in: document.text)
    if let rendered { return rendered.reveal(ReadingPosition(offset: range.location)) }
    layoutSubtreeIfNeeded()
    document.surface.selectedRange = range
    document.surface.reveal(range, policy: .center)
  }

  static func selectionRange(for lines: UntrustedLink.LineTarget, in text: TextRope) -> NSRange {
    let maxRow = max(0, text.lineCount - 1)
    switch lines {
    case .line(let line):
      let row = min(max(0, line - 1), maxRow)
      return NSRange(location: text.lineStart(row), length: 0)
    case .range(let range):
      let startRow = min(max(0, range.lowerBound - 1), maxRow)
      let endRow = min(max(0, range.upperBound - 1), maxRow)
      let start = text.lineStart(startRow)
      let end = NSMaxRange(text.contentRange(ofRow: endRow))
      return NSRange(location: start, length: max(0, end - start))
    }
  }

  func activate(_ url: URL) {
    guard let group, group.editor.document(at: url) != nil else { return }
    group.editor.activate(url)
    group.editor.selectScreen(.files)
    tree.reveal(url)
    focusEditor()
  }

  func requestClose(_ urls: [URL]) {
    guard let group else { return }
    let documents = urls.compactMap(group.editor.document(at:))
    let unsaved = documents.filter(\.isDirty).count
    guard unsaved > 0, let window else {
      group.editor.close(urls)
      return
    }
    let alert = UnsavedGate.alert(count: unsaved, language: localization.language)
    alert.beginSheetModal(for: window) { [weak self] response in
      guard let group = self?.group else { return }
      let open = documents.filter { group.editor.document(at: $0.url) === $0 }
      guard UnsavedGate.proceed(response, discarding: open.filter(\.isDirty)) else { return }
      group.editor.close(open.map(\.url))
    }
  }

  func closeFromTree(_ url: URL, markFrame: CGRect) {
    treeMarkPressGuard?.end()
    treeMarkPressGuard = nil
    if let window, let path = tree.relativePath(of: url) {
      treeMarkPressGuard = RowListPressGuard(
        window: window, frame: sideHost.convert(markFrame, to: nil)
      ) { [weak self] _ in self?.tree.openMarks[path] != nil }
    }
    requestClose([url])
  }

  func beginNew(isDirectory: Bool, in directory: String) {
    guard tree.canRead(directory) else { return SystemBeep.ring() }
    window?.makeFirstResponder(self)
    tree.beginNew(isDirectory: isDirectory, in: directory)
  }

  func beginRename(_ path: String, isDirectory: Bool) {
    guard tree.canRead(FileTree.parent(of: path)) else { return SystemBeep.ring() }
    window?.makeFirstResponder(self)
    tree.beginRename(path, isDirectory: isDirectory)
  }

  func inlineInputLostFocus(generation: Int) {
    let isScheduled = inlineInputFocusCheck != nil
    inlineInputFocusCheck = generation
    guard !isScheduled else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self, let generation = inlineInputFocusCheck else { return }
      inlineInputFocusCheck = nil
      settleInlineInputFocus(generation: generation)
    }
  }

  private func settleInlineInputFocus(generation: Int) {
    guard let window, tree.input?.generation == generation else { return }
    if window.firstResponder === window {
      window.makeFirstResponder(self)
      return
    }
    guard tree.explorerFocus != .input(generation: generation) else { return }
    tree.cancelInput(generation)
  }

  func inlineInputDidEnd() {
    guard tree.explorerFocus != .filter else { return }
    reclaimSidebarFocus()
  }

  func reclaimSidebarFocus() {
    endListFocusHold()
    guard let window else { return }
    let responder = window.firstResponder
    let strayed =
      responder === window || responder === self
      || (responder as? NSView)?.isDescendant(of: sideHost) == true
    if strayed { window.makeFirstResponder(focusTarget) }
  }

  func focusEditor() {
    endListFocusHold()
    window?.makeFirstResponder(focusTarget)
  }
}
