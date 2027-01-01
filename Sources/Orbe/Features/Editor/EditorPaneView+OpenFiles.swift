import AppKit
import OrbeEditorCore
import os

extension EditorPaneView {
  func refreshCurrentItem() {
    let next = currentItemValue
    let canOpen = next.map(canOpenList) ?? false
    if shell.currentItem != next { shell.currentItem = next }
    if shell.canOpenItemList != canOpen { shell.canOpenItemList = canOpen }
    guard itemList.isOpen else { return }
    guard canOpen, let owner = next.map(listOwner), itemList.owner === owner else {
      return itemList.close(.itemGone)
    }
    itemList.contentDidChange()
  }

  private func canOpenList(_ item: EditorShellModel.CurrentItem) -> Bool {
    switch item {
    case .file: true
    case .diff(let subject):
      switch subject.key.kind {
      case .pullRequest: true
      case .workingTree, .staged, .allChanges: !scm.changes.all.isEmpty
      case .commit(let commit):
        commit.origin.screen == .pullRequest || commitDetails.hasFiles(oid: commit.oid)
      }
    case .list(let id):
      switch id {
      case .pullRequestOverview: true
      case .allChanges, .section: !scm.changes.all.isEmpty
      case .commit(let oid, let origin):
        origin.screen == .pullRequest || commitDetails.hasFiles(oid: oid)
      }
    }
  }

  private func listOwner(_ item: EditorShellModel.CurrentItem) -> EditorItemListOwner {
    switch item {
    case .file: openFilesList
    case .diff, .list: changedFilesList
    }
  }

  private var currentItemValue: EditorShellModel.CurrentItem? {
    guard let session = faces?.editor else { return nil }
    guard session.screen == .files else {
      guard !sidebar.isOpen else { return nil }
      if let subject = headerSubject { return .diff(subject) }
      if let list = shownDiffList { return .list(list) }
      return nil
    }
    guard let document = session.activeDocument else { return nil }
    let isPreview = session.previewURL == document.url
    let parent = directory(of: document.url)
    return .file(
      EditorShellModel.CurrentFile(
        directory: parent.isEmpty ? "" : parent + "/",
        name: document.url.lastPathComponent, isPreview: isPreview,
        mark: EditorItemListRow.Mark(document), action: fileAction(of: document, in: session),
        showsKeepOpenKey: isPreview && showsSearchPanel && projectSearch.focusedArea == .results))
  }

  private func fileAction(
    of document: EditorDocument, in session: EditorSession
  ) -> EditorShellModel.FileAction? {
    if let form = session.form(of: document.url) {
      return .show(form == .code ? .rendered : .code)
    }
    guard ["html", "htm"].contains(document.url.pathExtension.lowercased()) else { return nil }
    return .openInBrowser(saves: document.isDirty)
  }

  func observeSearchFocus() {
    withObservationTracking {
      _ = projectSearch.focusedArea
    } onChange: { [weak self] in
      DispatchQueue.main.async {
        self?.refreshCurrentItem()
        self?.observeSearchFocus()
      }
    }
  }

  func refreshOpenMarks() {
    var marks: [String: EditorItemListRow.Mark] = [:]
    for document in faces?.editor.documents ?? [] {
      if let path = tree.relativePath(of: document.url) { marks[path] = .closable(document) }
    }
    tree.setOpenMarks(marks)
  }

  func keepCurrentOpen() {
    guard let session = faces?.editor, let url = session.activeURL else { return }
    session.pin(url)
  }

  func performFileAction(_ action: EditorShellModel.FileAction) {
    guard let session = faces?.editor, let document = session.activeDocument else { return }
    switch action {
    case .show(let form): session.setForm(form, of: document.url)
    case .openInBrowser: openInBrowser(document)
    }
  }

  private func openInBrowser(_ document: EditorDocument) {
    document.surface.commitMarkedText()
    guard document.isDirty else { return Self.openInBrowser(document.url) }
    saveEdited { Self.openInBrowser($0.url) }
  }

  private static func openInBrowser(_ url: URL) {
    DefaultBrowser.open(url) { error in
      SystemBeep.ring()
      Log.editor.error(
        """
        open in browser failed: \(Log.errorSummary(error), privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
    }
  }

  func toggleItemList() {
    if itemList.isOpen { return itemList.close(.toggle) }
    guard let item = shell.currentItem, shell.canOpenItemList else { return }
    itemList.open(listOwner(item))
  }

  func openFilesContent() -> EditorItemListContent {
    let language = localization.language
    let documents = faces?.editor.documents ?? []
    let files = documents.enumerated().map { index, document in
      fileRow(document, isCurrent: index == 0, closable: true)
    }
    let rows = OpenFilesRows(
      heading: .heading(
        title: L10n.string(.editorOpenFilesTitle, language), count: documents.count, key: "⌘P"),
      files: files, urls: documents.map(\.url))
    return EditorItemListContent(
      rows: rows, initialSelection: documents.dropFirst().first?.url ?? documents.first?.url,
      hints: [
        hint(.glyph(EditorGlyphs.returnKey), .editorItemListSwitch),
        hint(.glyph(EditorGlyphs.arrowRight), .editorItemListDetail),
        hint(.text("esc"), .editorItemListClose),
      ])
  }

  func openFileDetail(_ url: URL) -> EditorItemListContent? {
    guard let session = faces?.editor, let document = session.document(at: url) else { return nil }
    let language = localization.language
    var actions: [(id: OpenFileAction, title: String)] = []
    if session.previewURL == url {
      actions.append((.keepOpen(url), L10n.string(.editorOpenFilesKeepOpen, language)))
    }
    actions.append((.close(url), L10n.string(.editorOpenFilesCloseFile, language)))
    return EditorItemListContent(
      rows: OpenFileDetailRows(
        file: fileRow(document, isCurrent: session.activeDocument === document, closable: false),
        actions: actions),
      initialSelection: actions.first?.id,
      hints: [
        hint(.glyph(EditorGlyphs.returnKey), .editorItemListRun),
        hint(.glyph(EditorGlyphs.arrowLeft), .editorItemListBack),
        hint(.text("esc"), .editorItemListClose),
      ])
  }

  private func hint(_ key: EditorKeyCap.Content, _ label: L10nKey) -> EditorItemListHint {
    EditorItemListHint(key: key, label: L10n.string(label, localization.language))
  }

  private func fileRow(
    _ document: EditorDocument, isCurrent: Bool, closable: Bool
  ) -> EditorItemListRow.File {
    let language = localization.language
    let isPreview = faces?.editor.previewURL == document.url
    var tags: [String] = []
    if isCurrent { tags.append(L10n.string(.editorOpenFilesCurrent, language)) }
    if isPreview { tags.append(L10n.string(.editorOpenFilesPreview, language)) }
    let state = EditorItemListRow.Mark(document)
    return EditorItemListRow.File(
      name: document.url.lastPathComponent,
      isItalic: isPreview, directory: directory(of: document.url), tags: tags,
      mark: closable ? .closable(document) : .none,
      badge: faces?.editor.badge(of: document),
      closeLabel: L10n.string(.editorItemListClose, language),
      markLabel: markLabel(state))
  }

  private func markLabel(_ mark: EditorItemListRow.Mark) -> String? {
    switch mark {
    case .unsaved: L10n.string(.editorItemUnsaved, localization.language)
    case .diskChanged: L10n.string(.editorItemDiskChanged, localization.language)
    case .none, .close: nil
    }
  }

  private func directory(of url: URL) -> String {
    let root = URL(fileURLWithPath: tree.root).resolvingSymlinksInPath().path
    let parent = url.deletingLastPathComponent().path
    if parent == root { return "" }
    if parent.hasPrefix(root + "/") { return String(parent.dropFirst(root.count + 1)) }
    return (parent as NSString).abbreviatingWithTildeInPath
  }
}
