import Foundation
import OrbeEditorCore
import os

extension ProjectSearch: RootFilesObserver {
  static let refreshDelay: TimeInterval = 0.25

  func searchableDocuments() -> [ProjectSearchRun.Document] {
    documents().compactMap { document in
      guard let path = relativePath(of: document) else { return nil }
      return ProjectSearchRun.Document(path: path, text: document.text, version: document.version)
    }
  }

  func relativePath(of document: EditorDocument) -> String? {
    let path = GitWorktreeRoot.normalizedPath(document.url.path)
    guard path.hasPrefix(root + "/") else { return nil }
    let relative = String(path.dropFirst(root.count + 1))
    return DefaultExcludes.contains(relative) ? nil : relative
  }

  func document(at path: String) -> EditorDocument? {
    documents().first { relativePath(of: $0) == path }
  }

  func accept(_ files: [SearchFileMatches]) {
    let open = openDocuments()
    var kept: [SearchFileMatches] = []
    kept.reserveCapacity(files.count)
    for file in files {
      guard let document = open[file.path] else {
        kept.append(file)
        continue
      }
      if let span = file.document, span.version == document.version {
        searchedVersions[file.path] = span.version
        kept.append(file)
      } else if file.document != nil || searchedVersions[file.path] == nil {
        refresh(file.path)
      }
    }
    results.set(sorted: kept)
  }

  private func openDocuments() -> [String: EditorDocument] {
    var open: [String: EditorDocument] = [:]
    for document in documents() {
      if let path = relativePath(of: document) { open[path] = document }
    }
    return open
  }

  func documentDidEdit(_ document: EditorDocument, _ edits: [VersionedEdit]) {
    guard let path = relativePath(of: document), let before = results[path]?.count else { return }
    trackAnchor(path, edits.map(\.edit))
    if let version = edits.last?.version {
      results.track(path, EditSweep.batches(applied: edits.map(\.edit)), version: version)
    }
    if results[path]?.count == before { onGroundChange() } else { resultsDidChange() }
    scheduleRefresh(path)
  }

  func documentDidShow(_ document: EditorDocument) {
    guard let path = relativePath(of: document), let file = results[path] else { return }
    if file.document == nil {
      let dropped = results.attach(path, to: document.text, version: document.version)
      searchedVersions[path] = document.version
      resultsDidChange()
      if dropped { refresh(path) }
    } else if searchedVersions[path] != document.version {
      refresh(path)
    } else if results.dropDisagreeing(path, with: document.text) {
      resultsDidChange()
      refresh(path)
    }
  }

  func ground(for document: EditorDocument) -> (ranges: [NSRange], current: NSRange?) {
    guard let path = relativePath(of: document), let span = results[path]?.document,
      span.version == document.version
    else { return ([], nil) }
    let current = selection.flatMap { selection -> NSRange? in
      guard selection.path == path, let match = selection.match, match < span.ranges.count
      else { return nil }
      return span.ranges[match]
    }
    return (span.ranges, current)
  }

  private func scheduleRefresh(_ path: String) {
    let delay = refreshDelays[path] ?? EditorDelay()
    refreshDelays[path] = delay
    delay.run(after: Self.refreshDelay) { [weak self] in self?.refresh(path) }
  }

  func refresh(_ path: String) {
    refreshDelays[path]?.cancel()
    refreshCancels[path]?.withLock { $0 = true }
    guard let compiled, let document = document(at: path) else { return }
    let text = document.text
    let version = document.version
    let current = generation
    let cancelled = OSAllocatedUnfairLock(initialState: false)
    refreshCancels[path] = cancelled
    searchedVersions[path] = version
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      guard
        let found = LineMatches.search(
          text, compiled.regex, limit: ProjectSearchResults.limit,
          isCancelled: { cancelled.withLock { $0 } })
      else { return }
      let file = SearchFileMatches(
        path: path, matches: found.matches,
        document: .init(ranges: found.ranges, version: version))
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard let self, current == self.generation, !cancelled.withLock({ $0 }) else { return }
          self.accept([file])
          self.resultsDidChange()
        }
      }
    }
  }

  func cancelRefreshes() {
    for delay in refreshDelays.values { delay.cancel() }
    refreshDelays = [:]
    for cancelled in refreshCancels.values { cancelled.withLock { $0 = true } }
    refreshCancels = [:]
  }

  func revalidate() {
    for document in documents() {
      guard let path = relativePath(of: document), results.index(of: path) != nil,
        let searched = searchedVersions[path], searched != document.version
      else { continue }
      refresh(path)
    }
  }

  func liveDidChange() {
    if isLive {
      let files = RootFiles.shared(for: root)
      self.files = files
      files.addObserver(self)
      revalidate()
    } else {
      files?.removeObserver(self)
      files = nil
    }
  }

  func rootFiles(_ files: RootFiles, filesDidChange change: RootFiles.Change) {
    for document in documents() {
      guard let path = relativePath(of: document), results.index(of: path) != nil,
        change.includes(root + "/" + path)
      else { continue }
      scheduleRefresh(path)
    }
  }

  func rootFilesStatusDidChange(_ files: RootFiles) {}

  func rootFiles(_ files: RootFiles, versionDidChange version: RootFiles.Version) {}
}
