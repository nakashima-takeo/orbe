import Foundation
import OrbeEditorCore

@MainActor @Observable
final class FileTreeFilter {
  struct Result: Equatable, Sendable {
    let text: String
    let children: [String: [RootFiles.Entry]]
    let onlyChild: [String: String]
    let matchCount: Int
    let matchesTruncated: Bool
    let listTruncated: Bool
  }

  struct Index: Sendable {
    let root: URL
    let paths: [String]
    let names: [[UInt8]]
    let isTruncated: Bool
    let spelling: GitPathSpelling
  }

  static let matchLimit = 10_000
  static let waitDelay: TimeInterval = 0.3

  private(set) var text = ""
  private(set) var result: Result?
  private(set) var collapsed: Set<String> = []
  private(set) var isWaiting = false
  private(set) var listFailed = false
  @ObservationIgnored private(set) var isStale = true

  @ObservationIgnored private let root: URL
  @ObservationIgnored private let queue = DispatchQueue(
    label: "orbe.file-tree.filter", qos: .userInitiated)
  @ObservationIgnored private var index: Index?
  @ObservationIgnored private var isListing = false
  @ObservationIgnored private var listAgain = false
  @ObservationIgnored private var listGeneration = 0
  @ObservationIgnored private var isMatching = false
  @ObservationIgnored private var pendingText: String?
  @ObservationIgnored let waitDelay = EditorDelay()

  init(root: String) {
    self.root = URL(fileURLWithPath: root, isDirectory: true)
  }

  private(set) var isActive = false

  var shown: Result? { isActive ? result : nil }

  func setText(_ next: String, files: RootFiles?) {
    guard next != text else { return }
    text = next
    if isActive == next.isEmpty { isActive = !next.isEmpty }
    if !collapsed.isEmpty { collapsed = [] }
    waitDelay.cancel()
    guard !next.isEmpty else {
      result = nil
      isWaiting = false
      return
    }
    if isStale, let files { relist(files) }
    match(next)
    waitDelay.run(after: Self.waitDelay) { [weak self] in
      guard let self, isActive, result?.text != text, !listFailed else { return }
      isWaiting = true
    }
  }

  func toggle(_ head: String) {
    guard let result = shown else { return }
    var deepest = head
    while let child = result.onlyChild[deepest] { deepest += "/" + child }
    if collapsed.contains(deepest) {
      collapsed.remove(deepest)
    } else {
      collapsed.insert(deepest)
    }
  }

  func collapseAll() {
    guard let result = shown else { return }
    collapsed = Set(result.children.keys.filter { !$0.isEmpty })
  }

  func markStale() {
    isStale = true
  }

  func discardList() {
    listGeneration += 1
    listAgain = false
    index = nil
    isStale = true
    if listFailed { listFailed = false }
  }

  func relist(_ files: RootFiles) {
    guard files.isResolved else { return markStale() }
    isStale = false
    guard !isListing else {
      listAgain = true
      return
    }
    isListing = true
    let generation = listGeneration
    let spelling = files.spelling
    files.listFilterPaths { [weak self, weak files] list in
      guard let self else { return }
      isListing = false
      if generation == listGeneration { take(list, spelling: spelling, generation: generation) }
      if listAgain, let files {
        listAgain = false
        relist(files)
      }
    }
  }

  private func take(_ list: RootFiles.PathList, spelling: GitPathSpelling, generation: Int) {
    switch list {
    case .listed(let paths, let isTruncated):
      let root = self.root
      queue.async {
        let index = Self.index(
          root: root, paths: paths, isTruncated: isTruncated, spelling: spelling)
        DispatchQueue.main.async { [weak self] in
          guard let self, generation == listGeneration else { return }
          adopt(index)
        }
      }
    case .failed:
      isStale = true
      if index == nil {
        listFailed = true
        isWaiting = false
      }
    }
  }

  func adopt(_ index: Index) {
    self.index = index
    if listFailed { listFailed = false }
    match(text)
  }

  private func match(_ text: String) {
    guard !text.isEmpty, let index else { return }
    guard !isMatching else {
      pendingText = text
      return
    }
    isMatching = true
    queue.async {
      let result = Self.result(of: index, text: text)
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        isMatching = false
        receive(result)
        if let next = pendingText {
          pendingText = nil
          match(next)
        }
      }
    }
  }

  func receive(_ next: Result) {
    guard next.text == text else { return }
    waitDelay.cancel()
    if isWaiting { isWaiting = false }
    if next != result { result = next }
  }

  nonisolated static func fold(_ text: String) -> String {
    text.precomposedStringWithCanonicalMapping.lowercased()
  }

  nonisolated static func index(
    root: URL, paths: [String], isTruncated: Bool, spelling: GitPathSpelling = .exact
  ) -> Index {
    let names = paths.map { path in
      let name = path.split(separator: "/").last.map(String.init) ?? path
      return Array(fold(name).utf8)
    }
    return Index(
      root: root, paths: paths, names: names, isTruncated: isTruncated, spelling: spelling)
  }

  nonisolated static func result(of index: Index, text: String) -> Result {
    let query = Array(fold(text).utf8)
    var matched: [String] = []
    var truncated = false
    for (offset, name) in index.names.enumerated() where contains(name, query) {
      if matched.count == matchLimit {
        truncated = true
        break
      }
      matched.append(index.paths[offset])
    }
    var tree = ResultTree(root: index.root.path, spelling: index.spelling)
    for path in matched { tree.add(path) }
    var children: [String: [RootFiles.Entry]] = [:]
    var onlyChild: [String: String] = [:]
    for folder in Set(tree.files.keys).union(tree.folders.keys) {
      let base = folder.isEmpty ? index.root : index.root.appendingPathComponent(folder)
      let subfolders = (tree.folders[folder] ?? []).sorted(by: FileNameOrder.precedes)
      let names = (tree.files[folder] ?? []).sorted(by: FileNameOrder.precedes)
        .reduce(into: [String]()) { if $0.last != $1 { $0.append($1) } }
      children[folder] =
        subfolders.map {
          RootFiles.Entry(
            name: $0, url: base.appendingPathComponent($0, isDirectory: true), isDirectory: true)
        }
        + names.map {
          RootFiles.Entry(
            name: $0, url: base.appendingPathComponent($0, isDirectory: false), isDirectory: false)
        }
      if names.isEmpty, subfolders.count == 1 { onlyChild[folder] = subfolders[0] }
    }
    return Result(
      text: text, children: children, onlyChild: onlyChild, matchCount: matched.count,
      matchesTruncated: truncated, listTruncated: index.isTruncated)
  }

  private nonisolated static func contains(_ name: [UInt8], _ query: [UInt8]) -> Bool {
    guard let first = query.first else { return true }
    guard query.count <= name.count else { return false }
    var start = 0
    let last = name.count - query.count
    while start <= last {
      if name[start] == first {
        var offset = 1
        while offset < query.count, name[start + offset] == query[offset] { offset += 1 }
        if offset == query.count { return true }
      }
      start += 1
    }
    return false
  }
}

private struct ResultTree {
  private(set) var files: [String: [String]] = [:]
  private(set) var folders: [String: Set<String>] = [:]
  private let root: String
  private let spelling: GitPathSpelling
  private var placed = ["": ""]
  private var listed: [String: Set<String>] = [:]

  init(root: String, spelling: GitPathSpelling) {
    self.root = root
    self.spelling = spelling
  }

  mutating func add(_ path: String) {
    let folder = place(FileTree.parent(of: path))
    files[folder, default: []].append(diskName(of: FileTree.name(of: path), in: folder))
  }

  private mutating func place(_ folder: String) -> String {
    if let known = placed[folder] { return known }
    let parent = place(FileTree.parent(of: folder))
    let name = diskName(of: FileTree.name(of: folder), in: parent)
    folders[parent, default: []].insert(name)
    let path = FileTree.join(parent, name)
    placed[folder] = path
    return path
  }

  private mutating func diskName(of name: String, in folder: String) -> String {
    guard spelling.ignoresCase else { return name }
    let names = listed[folder] ?? read(folder)
    if names.contains(name) { return name }
    let key = spelling.key(name)
    return names.first { spelling.key($0) == key } ?? name
  }

  private mutating func read(_ folder: String) -> Set<String> {
    var names = Set<String>()
    RootFiles.forEachChild(of: FileTree.join(root, folder)) { name, _ in
      names.insert(name)
      return true
    }
    listed[folder] = names
    return names
  }
}
