import AppKit
import OrbeEditorCore

final class GroupFaces {
  let group: TabGroup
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

  init(group: TabGroup, editorSurfaces: EditorSurfaces = .shared) {
    self.group = group
    let (key, state) = (group.key, group.editorState)
    editor = MainActor.assumeIsolated {
      EditorSession(
        surfaces: editorSurfaces, root: key, defaultScreen: Self.defaultScreen(of: key),
        chosenScreen: state.screen)
    }
    view = GroupFacesView(editor: EditorPaneView(root: key))
    pendingDocuments = state.documents
    wireView()
    MainActor.assumeIsolated { view.editor.projectSearch.restore(state.search) }
  }

  private static func defaultScreen(of key: String) -> EditorScreen {
    GitWorktreeRoot.locate(cwd: key) == key ? .changes : .files
  }

  private func wireView() {
    view.editor.faces = self
    MainActor.assumeIsolated {
      view.editor.sessionDidChange()
      editor.onChange = { [weak self] in
        guard let self else { return }
        syncEditorState()
        view.editor.sessionDidChange()
        onEditorChange?()
      }
      view.editor.projectSearch.onQueryChange = { [weak self] in
        guard let self else { return }
        syncEditorState()
        onEditorChange?()
      }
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
      syncEditorState()
    }
  }

  @MainActor
  private func syncEditorState() {
    let opened = openedDocuments()
    group.editorState = EditorState(
      documents: pendingDocuments.map { opened?.merging($0) ?? $0 } ?? opened,
      screen: editor.chosenScreen, search: view.editor.projectSearch.query)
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

  func groupDidRekey() {
    let key = group.key
    view.editor.setRoot(key)
    MainActor.assumeIsolated {
      editor.rootDidChange(to: key, defaultScreen: Self.defaultScreen(of: key))
    }
  }

  func absorb(_ other: GroupFaces) {
    MainActor.assumeIsolated {
      other.view.editor.releaseBody()
      editor.adopt(from: other.editor)
    }
    let pending = other.pendingDocuments.take()
    other.group.editorState.documents = nil
    guard let pending else { return }
    if materialized {
      MainActor.assumeIsolated {
        editor.restore(paths: pending.open, active: pending.active, preview: pending.preview)
      }
    } else {
      pendingDocuments = pendingDocuments?.merging(pending) ?? pending
    }
    MainActor.assumeIsolated { syncEditorState() }
  }

  var editorLocation: WorkspaceTab.Location {
    let root = group.key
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

extension GroupFaces {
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
