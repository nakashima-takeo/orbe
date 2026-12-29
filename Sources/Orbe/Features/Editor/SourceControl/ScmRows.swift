import Foundation
import OrbeEditorCore

enum ScmSection: Hashable, CaseIterable {
  case staged
  case changes

  var diffKind: EditorDiff.Kind { self == .staged ? .staged : .workingTree }

  init?(_ kind: EditorDiff.Kind) {
    switch kind {
    case .staged: self = .staged
    case .workingTree: self = .changes
    case .allChanges, .pullRequest, .commit: return nil
    }
  }

  var other: ScmSection { self == .staged ? .changes : .staged }
}

enum ScmRowID: Hashable {
  case allChanges
  case section(ScmSection)
  case file(ScmSection, String)
}

struct ScmChanges {
  struct File: Equatable {
    let row: GitStatus.Row
    let badge: GitStatus.Badge
    let opensAsFile: Bool
    let discardMovesToTrash: Bool
    let submodule: GitStatus.SubmoduleChange?

    init(
      row: GitStatus.Row, badge: GitStatus.Badge, opensAsFile: Bool,
      discardMovesToTrash: Bool, submodule: GitStatus.SubmoduleChange? = nil
    ) {
      self.row = row
      self.badge = badge
      self.opensAsFile = opensAsFile
      self.discardMovesToTrash = discardMovesToTrash
      self.submodule = submodule
    }

    var path: String { row.path }
    var isConflicted: Bool { badge == .conflicted }
    var canStage: Bool { submodule != .content }
    var canDiscard: Bool { !isConflicted && submodule == nil }
  }

  let staged: [File]
  let changes: [File]
  let all: [File]
  let committable: [File]
  let discardable: [File]
  let head: String?
  let stagedVersions: [String: GitStatus.IndexVersion]
  let stagedKey: Int?
  private let stagedSetKey: Int
  private let changesSetKey: Int
  private let allSetKey: Int
  var count: Int { all.count }

  private init(
    staged: [File], changes: [File], all: [File], head: String?,
    stagedVersions: [String: GitStatus.IndexVersion]
  ) {
    self.staged = staged
    self.changes = changes
    self.all = all
    self.head = head
    self.stagedVersions = stagedVersions
    committable = changes.filter { !$0.isConflicted && $0.canStage }
    discardable = changes.filter(\.canDiscard)
    if staged.isEmpty {
      stagedKey = nil
    } else {
      var hasher = Hasher()
      hasher.combine(head)
      hasher.combine(stagedVersions)
      stagedKey = hasher.finalize()
    }
    stagedSetKey = Self.setKey(of: staged)
    changesSetKey = Self.setKey(of: changes)
    allSetKey = Self.setKey(of: all)
  }

  static let empty = ScmChanges(staged: [], changes: [], all: [], head: nil, stagedVersions: [:])

  func fileSetKey(for id: DiffListID) -> Int {
    switch id {
    case .allChanges: allSetKey
    case .section(.staged): stagedSetKey
    case .section(.changes): changesSetKey
    case .pullRequestOverview, .commit: 0
    }
  }

  func files(in section: ScmSection) -> [File] {
    switch section {
    case .staged: staged
    case .changes: changes
    }
  }

  func file(in section: ScmSection, path: String) -> File? {
    index(in: section, path: path).map { files(in: section)[$0] }
  }

  func file(inAll path: String) -> File? {
    index(inAll: path).map { all[$0] }
  }

  func index(in section: ScmSection, path: String) -> Int? {
    FileNameOrder.index(of: path, in: files(in: section), path: \.path)
  }

  func index(inAll path: String) -> Int? {
    FileNameOrder.index(of: path, in: all, path: \.path)
  }

  private struct IndexedEntry {
    let key: FileNameOrder.PathKey
    let path: String
    let entry: GitStatus.Entry
  }

  static func build(_ status: GitStatus) -> ScmChanges {
    let entries = status.entries.compactMap { path, entry -> IndexedEntry? in
      guard entry.isConflicted || entry.staged != nil || entry.unstaged != nil else { return nil }
      var path = path
      path.makeContiguousUTF8()
      return IndexedEntry(key: FileNameOrder.PathKey(path), path: path, entry: entry)
    }.sorted { FileNameOrder.comparePaths($0.key, $1.key) == .orderedAscending }
    var staged: [File] = []
    var changes: [File] = []
    var all: [File] = []
    all.reserveCapacity(entries.count)
    for item in entries {
      let path = item.path
      let entry = item.entry
      let row = GitStatus.Row(path: path, originalPath: entry.originalPath)
      let opens = entry.workingTree == .file
      all.append(
        File(
          row: row, badge: allBadge(of: entry), opensAsFile: opens,
          discardMovesToTrash: entry.discardMovesToTrash, submodule: entry.unstagedSubmodule))
      if entry.isConflicted {
        changes.append(
          File(row: row, badge: .conflicted, opensAsFile: opens, discardMovesToTrash: false))
        continue
      }
      if let change = entry.staged {
        staged.append(
          File(row: row, badge: .init(change), opensAsFile: opens, discardMovesToTrash: false))
      }
      if let change = entry.unstaged {
        changes.append(
          File(
            row: row, badge: .init(change), opensAsFile: opens,
            discardMovesToTrash: entry.discardMovesToTrash, submodule: entry.unstagedSubmodule))
      }
    }
    return ScmChanges(
      staged: staged, changes: changes, all: all, head: status.branch?.commit,
      stagedVersions: status.stagedVersions)
  }

  private static func allBadge(of entry: GitStatus.Entry) -> GitStatus.Badge {
    if entry.isConflicted { return .conflicted }
    if entry.workingTree == .absent { return .deleted }
    if !entry.existsInHead {
      return entry.staged == nil && entry.unstaged == .untracked ? .untracked : .added
    }
    return .modified
  }

  private static func setKey(of files: [File]) -> Int {
    var hasher = Hasher()
    for file in files { hasher.combine(file.path) }
    return hasher.finalize()
  }

  static func count(_ status: GitStatus) -> Int {
    status.entries.values.reduce(0) { count, entry in
      count + (entry.isConflicted || entry.staged != nil || entry.unstaged != nil ? 1 : 0)
    }
  }
}

extension FileNameOrder {
  static func index<Item>(of path: String, in items: [Item], path itemPath: (Item) -> String)
    -> Int?
  {
    let key = PathKey(path)
    func order(_ item: Item) -> ComparisonResult { comparePaths(PathKey(itemPath(item)), key) }
    var low = 0
    var high = items.count
    while low < high {
      let middle = (low + high) / 2
      if order(items[middle]) == .orderedAscending { low = middle + 1 } else { high = middle }
    }
    while low < items.count, order(items[low]) == .orderedSame {
      if itemPath(items[low]) == path { return low }
      low += 1
    }
    return nil
  }
}
