import AppKit
import Foundation

@MainActor @Observable
final class FileTree: RootFilesObserver {
  let root: String
  private(set) var expanded: Set<String> = []
  private(set) var entries: [String: [RootFiles.Entry]] = [:]
  private(set) var status: GitStatus?
  private(set) var openMarks: [String: EditorItemListRow.Mark] = [:]
  private(set) var onlyChild: [String: String] = [:]
  enum ExplorerFocus: Hashable {
    case filter
    case input(generation: Int)
  }

  var explorerFocus: ExplorerFocus? {
    didSet { if explorerFocus != oldValue { explorerFocusDidChange(from: oldValue) } }
  }
  var isExplorerShown = false {
    didSet { if isExplorerShown, !oldValue { refreshFilterListIfStale() } }
  }
  @ObservationIgnored let filter: FileTreeFilter
  struct Selection: Equatable {
    let path: String
    let isDirectory: Bool
  }

  private(set) var selection: Selection?
  var selected: String? { selection?.path }
  var menuTarget: String?
  var input: InlineInput? {
    didSet { if oldValue != nil, input == nil { onInputEnded?() } }
  }
  @ObservationIgnored var inputGeneration = 0
  @ObservationIgnored var onCreated: ((URL) -> Void)?
  @ObservationIgnored var onRename: ((PathMove) -> Bool)?
  @ObservationIgnored var onInputEnded: (() -> Void)?
  @ObservationIgnored private(set) var files: RootFiles?
  @ObservationIgnored private let lookahead: FileTreeLookahead
  @ObservationIgnored var scrollOffset: CGFloat = 0
  @ObservationIgnored var scrolledSelection: String?
  var hasLoadedEntries: Bool { filter.shown != nil || entries[""] != nil }

  var isLive = false {
    didSet {
      guard isLive != oldValue else { return }
      if isLive {
        let files = RootFiles.shared(for: root)
        self.files = files
        files.addObserver(self)
        reloadAll()
        if let status = files.status { self.status = status }
        filter.markStale()
        refreshFilterListIfStale()
      } else {
        files?.removeObserver(self)
        files = nil
      }
    }
  }

  init(root: String) {
    self.root = root
    lookahead = FileTreeLookahead(root: root)
    filter = FileTreeFilter(root: root)
  }

  func toggle(_ head: String) {
    if filter.shown != nil { return filter.toggle(head) }
    if expanded.contains(deepest(from: head)) {
      collapse(head)
    } else {
      var path = head
      expand(path)
      while let child = onlyChild[path] {
        path = Self.join(path, child)
        expand(path)
      }
    }
    selection = Selection(path: deepest(from: head), isDirectory: true)
  }

  func collapseAll() {
    if filter.shown != nil { return filter.collapseAll() }
    expanded = []
    entries = entries.filter { $0.key.isEmpty }
    input = nil
  }

  func reveal(_ url: URL) {
    guard let path = relativePath(of: url) else {
      selection = nil
      return
    }
    revealPath(path, isDirectory: false)
  }

  func revealPath(_ path: String, isDirectory: Bool) {
    for ancestor in Self.ancestors(of: path) { expand(ancestor) }
    selection = Selection(path: path, isDirectory: isDirectory)
  }

  func expand(_ directory: String) {
    guard !directory.isEmpty else { return }
    expanded.insert(directory)
    if entries[directory] == nil { reload(directory) }
  }

  private func collapse(_ directory: String) {
    for path in expanded where path == directory || path.hasPrefix(directory + "/") {
      expanded.remove(path)
      entries[path] = nil
    }
    if let input, input.directory == directory || input.directory.hasPrefix(directory + "/") {
      self.input = nil
    }
  }

  func setOpenMarks(_ marks: [String: EditorItemListRow.Mark]) {
    if marks != openMarks { openMarks = marks }
  }

  private func reloadAll() {
    var lookaheads = Set<String>()
    reload("", fresh: true, lookaheads: &lookaheads)
    for directory in expanded.sorted(by: { $0.count < $1.count }) where expanded.contains(directory)
    {
      reload(directory, fresh: true, lookaheads: &lookaheads)
    }
    requestLookahead(lookaheads)
    endRenameIfRowIsGone()
  }

  func reload(_ directory: String) {
    var lookaheads = Set<String>()
    reload(directory, fresh: false, lookaheads: &lookaheads)
    requestLookahead(lookaheads)
  }

  private func reload(_ directory: String, fresh: Bool, lookaheads: inout Set<String>) {
    guard let files else { return }
    let isNew = fresh || entries[directory] == nil
    if let list = try? files.entries(of: url(of: directory)) {
      entries[directory] = list
      let folders = list.filter(\.isDirectory).map { Self.join(directory, $0.name) }
      let present = Set(folders)
      for path in expanded where Self.parent(of: path) == directory && !present.contains(path) {
        collapse(path)
      }
      var memo = onlyChild
      memo[directory] = list.count == 1 && list[0].isDirectory ? list[0].name : nil
      for path in memo.keys where Self.isGone(path, under: directory, present: present) {
        memo[path] = nil
      }
      if memo != onlyChild { onlyChild = memo }
      if isNew { lookaheads.formUnion(present.subtracting(expanded)) }
    } else if directory.isEmpty {
      entries[directory] = []
    } else {
      collapse(directory)
      entries[directory] = nil
    }
  }

  private func requestLookahead(_ paths: Set<String>) {
    guard let files, files.isResolved else { return }
    guard files.repo != nil else {
      let stale = paths.filter { onlyChild[$0] != nil && !expanded.contains($0) }
      if !stale.isEmpty { onlyChild = onlyChild.filter { !stale.contains($0.key) } }
      return
    }
    lookahead.request(paths) { [weak self] result in
      guard let self else { return }
      var memo = onlyChild
      for (path, child) in result where !expanded.contains(path) { memo[path] = child }
      if memo != onlyChild { onlyChild = memo }
      endRenameIfRowIsGone()
    }
  }

  func rootFiles(_ files: RootFiles, filesDidChange change: RootFiles.Change) {
    switch change {
    case .scanAll: reloadAll()
    case .paths(let changed): refresh(changed.paths.compactMap(relativePath(ofAbsolute:)))
    }
    filterSawChange()
  }

  private func refresh(_ paths: [String], reloading directories: Set<String> = []) {
    var directories = directories
    var direct = Set<String>()
    var lookaheads = Set<String>()
    for path in paths {
      var listed = Self.parent(of: path)
      while !listed.isEmpty, !expanded.contains(listed) { listed = Self.parent(of: listed) }
      let child = Self.child(of: listed, toward: path)
      if child == path {
        directories.insert(listed)
        direct.insert(child)
      } else if !expanded.contains(child) {
        lookaheads.insert(child)
      }
    }
    for directory in directories.sorted(by: { $0.count < $1.count })
    where directory.isEmpty || expanded.contains(directory) {
      reload(directory, fresh: false, lookaheads: &lookaheads)
    }
    for child in direct where !expanded.contains(child) && isListedFolder(child) {
      lookaheads.insert(child)
    }
    requestLookahead(lookaheads)
    endRenameIfRowIsGone()
  }

  func pathsDidMove(_ move: PathMove) {
    func moved(_ path: String) -> String { move.destination(of: path) ?? path }
    let reopened = Set(expanded.compactMap(move.destination(of:)))
    expanded = Set(expanded.map(moved))
    entries = Dictionary(entries.map { (moved($0.key), $0.value) }, uniquingKeysWith: { $1 })
    var memo: [String: String] = [:]
    for (path, child) in onlyChild {
      memo[moved(path)] = Self.name(of: moved(Self.join(path, child)))
    }
    onlyChild = memo
    selection = selection.map { Selection(path: moved($0.path), isDirectory: $0.isDirectory) }
    scrolledSelection = scrolledSelection.map(moved)
    input = input?.moved(by: move)
    refresh([move.from, move.to], reloading: reopened)
    filterSawChange()
  }

  func pathDidDisappear(_ path: String) {
    refresh([path])
    if let selected, selected == path || selected.hasPrefix(path + "/") { selection = nil }
    filterSawChange()
  }

  func rootFilesDidResolve(_ files: RootFiles) {
    requestLookahead(listedFolders.subtracting(expanded))
    endRenameIfRowIsGone()
    filterSawChange()
  }

  func rootFilesStatusDidChange(_ files: RootFiles) {
    if let status = files.status { self.status = status }
  }

  func rootFiles(_ files: RootFiles, versionDidChange version: RootFiles.Version) {}

  func setFilterText(_ text: String) {
    filter.setText(text, files: files)
    if text.isEmpty, explorerFocus != .filter { filter.discardList() }
  }

  private func explorerFocusDidChange(from old: ExplorerFocus?) {
    if explorerFocus == .filter {
      if filter.isStale, let files { filter.relist(files) }
    } else if old == .filter, !filter.isActive {
      filter.discardList()
    }
  }

  private func filterSawChange() {
    if filter.isActive, isExplorerShown, let files {
      filter.relist(files)
    } else {
      filter.markStale()
    }
  }

  private func refreshFilterListIfStale() {
    if filter.isActive, isExplorerShown, filter.isStale, let files { filter.relist(files) }
  }
}
