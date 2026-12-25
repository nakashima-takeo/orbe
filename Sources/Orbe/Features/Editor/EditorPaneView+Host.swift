import AppKit
import OrbeEditorCore

extension EditorPaneView: TextSurfaceHost {
  func openFiles(_ urls: [URL]) {
    for url in urls where !Self.isDirectory(url) { open(url, as: .pinned) }
  }

  func insertionText(forFiles urls: [URL]) -> String {
    let root = URL(fileURLWithPath: tree.root).standardizedFileURL.path
    return urls.map { url in
      let path = url.standardizedFileURL.path
      return path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : path
    }.joined(separator: " ")
  }

  func openLink(_ raw: String) { openLink(raw, heading: nil) }

  func openLink(_ raw: String, heading: String?) {
    let link = UntrustedLink(raw, allowsFileLineFragment: true)
    let decision = link.decision
    switch decision {
    case .allow(let target):
      target.open { [weak self] url, lines in
        let target = lines.map(DocumentTarget.pointed) ?? heading.map(DocumentTarget.heading)
        self?.openTextLink(url, at: target, link: link)
      }
    case .confirm(let url):
      UntrustedLinkAlert.confirm(
        url, display: link.displayString(for: decision), origin: .editor,
        language: localization.language, in: window)
    case .block(let reason):
      UntrustedLinkAlert.block(
        reason, display: link.displayString(for: decision), copy: link.copyString,
        language: localization.language, in: window)
    }
  }

  private func openTextLink(_ url: URL, at target: DocumentTarget?, link: UntrustedLink) {
    let directory = (GitWorktreeRoot.normalizedPath(url.path) as NSString).deletingLastPathComponent
    let fileWorktreeRoot = GitWorktreeRoot.locate(cwd: directory)
    let groupWorktreeRoot = GitWorktreeRoot.locate(cwd: tree.root)
    if let fileWorktreeRoot, fileWorktreeRoot != groupWorktreeRoot {
      UntrustedLinkAlert.confirm(
        url, display: link.displayString(for: .confirm(url)), origin: .editor,
        language: localization.language, in: window,
        message: L10n.string(.linkConfirmMessageExternalGitRepo, localization.language)
      ) { [weak self] in
        self?.open(url, as: .pinned, at: target)
      }
      return
    }
    open(url, as: .pinned, at: target)
  }

  func hoveredLinkDidChange(_ url: String?, at windowPoint: NSPoint?) {
    applyHoveredLink(url, at: windowPoint)
  }

  func consumeEscape() -> Bool {
    guard findField.model != nil else { return false }
    closeSearch()
    return true
  }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    droppedFiles(sender).isEmpty ? [] : .copy
  }

  override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    draggingEntered(sender)
  }

  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    let files = droppedFiles(sender)
    guard !files.isEmpty else { return false }
    openFiles(files)
    return true
  }

  private func droppedFiles(_ info: NSDraggingInfo) -> [URL] {
    let urls =
      info.draggingPasteboard.readObjects(
        forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    return urls.filter { !Self.isDirectory($0) }
  }

  private static func isDirectory(_ url: URL) -> Bool {
    (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
  }
}
