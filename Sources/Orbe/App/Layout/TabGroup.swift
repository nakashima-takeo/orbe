import AppKit
import OrbeEditorCore

final class TabGroup {
  private(set) var key: String
  let editor: EditorSession
  let view: GroupFacesView
  private var pendingDocuments: EditorState.OpenDocuments?
  private var materialized = false

  var onEditorChange: (() -> Void)?
  var onWindowCommand: ((WindowCommand) -> Void)?
  var onEnterReference: ((FileReference) -> Void)?
  var onOpenTab: ((URL) -> Void)?
  var onRename: ((PathMove) -> Bool)?
  var onMoveToTrash: ((URL) -> Void)?
  var onLocationChange: (() -> Void)?

  deinit {
    let pane = view.editor
    MainActor.assumeIsolated { pane.releaseBody() }
  }

  init(key: String, state: EditorState? = nil, editorSurfaces: EditorSurfaces = .shared) {
    self.key = key
    editor = MainActor.assumeIsolated {
      EditorSession(
        surfaces: editorSurfaces, root: key, defaultScreen: Self.defaultScreen(of: key),
        chosenScreen: state?.screen)
    }
    view = GroupFacesView(editor: EditorPaneView(root: key))
    pendingDocuments = state?.documents
    wireView()
    if let search = state?.search {
      MainActor.assumeIsolated { view.editor.projectSearch.restore(search) }
    }
  }

  private static func defaultScreen(of key: String) -> EditorScreen {
    GitWorktreeRoot.locate(cwd: key) == key ? .changes : .files
  }

  private func wireView() {
    view.editor.group = self
    MainActor.assumeIsolated {
      view.editor.sessionDidChange()
      editor.onChange = { [weak self] in
        guard let self else { return }
        view.editor.sessionDidChange()
        onEditorChange?()
      }
      view.editor.projectSearch.onQueryChange = { [weak self] in self?.onEditorChange?() }
      view.editor.onPullRequestChange = { [weak self] in self?.onLocationChange?() }
      editor.onFocusChange = { [weak self] in self?.view.editor.focusDidChange() }
    }
  }

  func materialize() {
    guard !materialized else { return }
    materialized = true
    guard let pending = pendingDocuments.take() else { return }
    MainActor.assumeIsolated {
      editor.restore(paths: pending.open, active: pending.active, preview: pending.preview)
    }
  }

  func unsavedDocuments() -> [EditorDocument] {
    MainActor.assumeIsolated { editor.documentsToDiscard() }
  }

  @discardableResult
  func openFile(_ url: URL, countsAsOpened: Bool = false) throws -> EditorDocument {
    try MainActor.assumeIsolated {
      let document = try editor.open(url, as: .pinned, countsAsOpened: countsAsOpened)
      editor.selectScreen(.files)
      return document
    }
  }

  func openDiff(_ id: EditorDiff.Key) throws {
    try MainActor.assumeIsolated {
      try view.editor.openDiff(id)
      editor.selectScreen(id.kind.screen)
    }
  }

  func requestWindowCommand(_ command: WindowCommand) {
    onWindowCommand?(command)
  }

  func rekey(_ key: String) {
    self.key = key
    view.editor.setRoot(key)
    MainActor.assumeIsolated {
      editor.rootDidChange(to: key, defaultScreen: Self.defaultScreen(of: key))
    }
  }

  func absorb(_ other: TabGroup) {
    MainActor.assumeIsolated {
      other.view.editor.releaseBody()
      editor.adopt(from: other.editor)
    }
    guard let pending = other.pendingDocuments.take() else { return }
    if materialized {
      MainActor.assumeIsolated {
        editor.restore(paths: pending.open, active: pending.active, preview: pending.preview)
      }
    } else {
      pendingDocuments = pendingDocuments?.merging(pending) ?? pending
    }
  }

  func groupState() -> GroupState? {
    let state: EditorState = MainActor.assumeIsolated {
      let opened = openedDocuments()
      let open = pendingDocuments.map { opened?.merging($0) ?? $0 } ?? opened
      return EditorState(
        documents: open, screen: editor.chosenScreen, search: view.editor.projectSearch.query)
    }
    guard !state.isEmpty else { return nil }
    return GroupState(root: key, editor: state)
  }

  var editorLocation: WorkspaceTab.Location {
    let root = key
    return MainActor.assumeIsolated {
      switch editor.screen {
      case .changes: return .root(root)
      case .pullRequest:
        guard let state = view.editor.pullRequest.state else { return .root(root) }
        return .pullRequest(number: state.key.id.number, root: root)
      case .files:
        guard let path = editor.activeDocument?.url.path else { return .root(root) }
        guard path.hasPrefix(root + "/") else { return .absolute(path) }
        return .file(root: root, relative: String(path.dropFirst(root.count + 1)))
      }
    }
  }

  @MainActor
  private func openedDocuments() -> EditorState.OpenDocuments? {
    guard let active = editor.activeDocument else { return nil }
    return EditorState.OpenDocuments(
      open: editor.documents.map(\.url.path), active: active.url.path,
      preview: editor.previewURL?.path)
  }
}

extension TabGroup {
  struct MovePlan {
    fileprivate let documents: EditorSession.MovePlan
    fileprivate let pending: EditorState.OpenDocuments?
  }

  func plan(_ move: PathMove) -> MovePlan? {
    MainActor.assumeIsolated { editor.plan(move) }.map {
      MovePlan(documents: $0, pending: pendingDocuments?.moved(by: move))
    }
  }

  func apply(_ plan: MovePlan, of move: PathMove) {
    MainActor.assumeIsolated {
      editor.apply(plan.documents)
      view.editor.pathsDidMove(move)
      pendingDocuments = plan.pending
      editor.settleDiffs(plan.documents)
      editor.onChange?()
    }
  }

  func openedDocuments(in path: String) -> [ObjectIdentifier: URL] {
    MainActor.assumeIsolated {
      let inside = editor.documents.filter {
        let document = GitWorktreeRoot.normalizedPath(evenIfMissing: $0.url.path)
        return document == path || document.hasPrefix(path + "/")
      }
      return Dictionary(uniqueKeysWithValues: inside.map { (ObjectIdentifier($0), $0.url) })
    }
  }

  func didMoveToTrash(_ url: URL, opened: [ObjectIdentifier: URL]) {
    MainActor.assumeIsolated {
      view.editor.pathDidDisappear(url)
      let closing = editor.documents.filter {
        opened[ObjectIdentifier($0)] == $0.url && !$0.isDirty
      }
      editor.close(closing.map(\.url))
    }
  }
}
