import Foundation

enum PrRowID: Hashable {
  case overview
  case folder(String)
  case file(String)
}

struct PrFilter: Equatable {
  var text = ""
  var unviewedOnly = false
  var commentedOnly = false

  var isActive: Bool { !text.isEmpty || unviewedOnly || commentedOnly }
}

struct PrLayout {
  enum Item: Equatable {
    case overview
    case folder(path: String, names: [String], depth: Int, isOpen: Bool, files: [String])
    case file(path: String, change: GitHubPullRequestContent.Change, depth: Int)
  }

  static let empty = PrLayout(items: [], matchCount: 0)

  let items: [Item]
  let matchCount: Int
  let index: [PrRowID: Int]
  let filesRows: Range<Int>

  init(items: [Item], matchCount: Int) {
    self.items = items
    self.matchCount = matchCount
    var index: [PrRowID: Int] = [:]
    for (row, item) in items.enumerated() {
      switch item {
      case .overview: index[.overview] = row
      case .folder(let path, let names, _, _, _):
        for covered in Self.coveredPaths(path, levels: names.count) {
          index[.folder(covered)] = row
        }
      case .file(let path, _, _): index[.file(path)] = row
      }
    }
    self.index = index
    let start = index[.overview].map { $0 + 1 } ?? 0
    filesRows = min(start, items.count)..<items.count
  }

  func id(at row: Int) -> PrRowID {
    switch items[row] {
    case .overview: .overview
    case .folder(let path, _, _, _, _): .folder(path)
    case .file(let path, _, _): .file(path)
    }
  }

  func depth(at row: Int) -> Int {
    switch items[row] {
    case .overview: 0
    case .folder(_, _, let depth, _, _), .file(_, _, let depth): depth
    }
  }

  func reselect(_ selection: PrRowID, from previous: PrLayout, isCollapsed: (Int) -> Bool)
    -> PrRowID?
  {
    if let visible = Self.ancestors(of: selection).lazy.compactMap({ self.index[$0] }).first,
      isCollapsed(visible)
    {
      return id(at: visible)
    }
    if case .folder(let folder) = selection,
      let first = filesRows.lazy.map(id(at:)).first(where: {
        if case .file(let path) = $0 { path.hasPrefix(folder + "/") } else { false }
      })
    {
      return first
    }
    guard let old = previous.index[selection], previous.filesRows.contains(old),
      !filesRows.isEmpty
    else { return nil }
    let offset = min(old - previous.filesRows.lowerBound, filesRows.count - 1)
    return id(at: filesRows.lowerBound + offset)
  }

  func parent(of row: Int) -> Int? {
    let path: String
    switch items[row] {
    case .overview: return nil
    case .folder(let deepest, let names, _, _, _):
      path = Self.coveredPaths(deepest, levels: names.count).first ?? deepest
    case .file(let file, _, _): path = file
    }
    return Self.ancestors(of: .file(path)).lazy.compactMap { self.index[$0] }.first
  }

  static func ancestors(of id: PrRowID) -> [PrRowID] {
    switch id {
    case .file(let path), .folder(let path):
      var folders: [PrRowID] = []
      var directory = (path as NSString).deletingLastPathComponent
      while !directory.isEmpty {
        folders.append(.folder(directory))
        directory = (directory as NSString).deletingLastPathComponent
      }
      return folders
    case .overview: return []
    }
  }

  static func coveredPaths(_ path: String, levels: Int) -> [String] {
    var paths = [path]
    var directory = path
    for _ in 1..<max(1, levels) {
      directory = (directory as NSString).deletingLastPathComponent
      paths.append(directory)
    }
    return paths.reversed()
  }

  static func build(
    _ ordered: [GitHubPullRequestContent.File], asTree: Bool,
    matches: (GitHubPullRequestContent.File) -> Bool, keep: String?,
    isClosed: (String) -> Bool
  ) -> PrLayout {
    var matchCount = 0
    let files = ordered.filter { file in
      let matched = matches(file)
      if matched { matchCount += 1 }
      return matched || file.path == keep
    }
    var items: [Item] = [.overview]
    items +=
      asTree
      ? tree(files, isClosed: isClosed)
      : files.map { .file(path: $0.path, change: $0.change, depth: 0) }
    return PrLayout(items: items, matchCount: matchCount)
  }

  private static func tree(
    _ ordered: [GitHubPullRequestContent.File], isClosed: (String) -> Bool
  ) -> [Item] {
    let links = chainLinks(ordered)
    var items: [Item] = []
    var stack: [String] = []
    var hiddenFrom: Int?
    for (offset, file) in ordered.enumerated() {
      let rows = folderRows(of: file.path, links: links)
      var common = 0
      while common < min(stack.count, rows.count), stack[common] == rows[common].path {
        common += 1
      }
      stack.removeLast(stack.count - common)
      if let hidden = hiddenFrom, stack.count < hidden { hiddenFrom = nil }
      while stack.count < rows.count {
        let row = rows[stack.count]
        stack.append(row.path)
        guard hiddenFrom == nil else { continue }
        let isOpen = !coveredPaths(row.path, levels: row.names.count).contains(where: isClosed)
        items.append(
          .folder(
            path: row.path, names: row.names, depth: stack.count - 1, isOpen: isOpen,
            files: ordered[offset...].prefix { $0.path.hasPrefix(row.path + "/") }.map(\.path)))
        if !isOpen { hiddenFrom = stack.count }
      }
      if hiddenFrom == nil {
        items.append(.file(path: file.path, change: file.change, depth: rows.count))
      }
    }
    return items
  }

  private static func chainLinks(_ files: [GitHubPullRequestContent.File]) -> Set<String> {
    var children: [String: Set<String>] = [:]
    var holdsFiles: Set<String> = []
    for file in files {
      var parent = ""
      for name in file.path.split(separator: "/").dropLast() {
        let path = parent.isEmpty ? String(name) : parent + "/" + name
        if !parent.isEmpty { children[parent, default: []].insert(path) }
        parent = path
      }
      if !parent.isEmpty { holdsFiles.insert(parent) }
    }
    return Set(
      children.lazy.filter { $0.value.count == 1 && !holdsFiles.contains($0.key) }.map(\.key))
  }

  private static func folderRows(of path: String, links: Set<String>) -> [(
    path: String, names: [String]
  )] {
    var rows: [(path: String, names: [String])] = []
    var names: [String] = []
    var prefix = ""
    for name in path.split(separator: "/").dropLast().map(String.init) {
      prefix = prefix.isEmpty ? name : prefix + "/" + name
      names.append(name)
      if !links.contains(prefix) {
        rows.append((prefix, names))
        names = []
      }
    }
    return rows
  }
}
