import Foundation

struct GitStatus: Equatable {
  enum Change: Equatable {
    case modified, added, deleted, renamed, copied, typeChanged, unmerged, untracked
  }

  enum SubmoduleChange: Equatable {
    case commit(dirty: Bool)
    case content
  }

  enum EntryKind: Equatable {
    case absent, file, submodule

    init(mode: Substring) {
      switch mode {
      case "000000": self = .absent
      case "160000": self = .submodule
      default: self = .file
      }
    }
  }

  struct Entry: Equatable {
    let staged: Change?
    let unstaged: Change?
    let originalPath: String?
    let unstagedSubmodule: SubmoduleChange?
    let workingTree: EntryKind
    let head: EntryKind

    var existsInHead: Bool { head != .absent }

    init(
      staged: Change?, unstaged: Change?, originalPath: String? = nil,
      unstagedSubmodule: SubmoduleChange? = nil, workingTree: EntryKind = .file,
      head: EntryKind = .file
    ) {
      self.staged = staged
      self.unstaged = unstaged
      self.originalPath = originalPath
      self.unstagedSubmodule = unstagedSubmodule
      self.workingTree = workingTree
      self.head = head
    }

    var isConflicted: Bool { staged == .unmerged || unstaged == .unmerged }

    var stagedOriginalPath: String? {
      staged == .renamed || staged == .copied ? originalPath : nil
    }

    var discardMovesToTrash: Bool {
      switch unstaged {
      case .untracked?, .added?, .renamed?: true
      default: false
      }
    }
  }

  struct Branch: Equatable {
    let name: String?
    let commit: String?
    let upstream: Upstream?
  }

  struct Upstream: Equatable {
    let name: String
    let divergence: Divergence?
  }

  struct Divergence: Equatable {
    let ahead: Int
    let behind: Int
  }

  struct Row: Hashable {
    let path: String
    let originalPath: String?

    var paths: [String] { [path] + (originalPath.map { [$0] } ?? []) }
  }

  enum IndexVersion: Hashable {
    case absent
    case entry(mode: String, object: String)

    init(mode: Substring, object: Substring) {
      self = mode == "000000" ? .absent : .entry(mode: String(mode), object: String(object))
    }
  }

  enum Badge: Equatable {
    case modified, added, deleted, untracked, conflicted

    init(_ change: Change) {
      switch change {
      case .added: self = .added
      case .deleted: self = .deleted
      case .untracked: self = .untracked
      case .unmerged: self = .conflicted
      default: self = .modified
      }
    }
  }

  let entries: [String: Entry]
  let untrackedDirectories: [String]
  let branch: Branch?
  let stagedVersions: [String: IndexVersion]
  private let spelling: GitPathSpelling
  private let folded: [String: String]

  init(
    entries: [String: Entry], untrackedDirectories: [String], branch: Branch?,
    stagedVersions: [String: IndexVersion], spelling: GitPathSpelling = .exact
  ) {
    self.entries = entries
    self.untrackedDirectories = untrackedDirectories
    self.branch = branch
    self.stagedVersions = stagedVersions
    self.spelling = spelling
    folded = spelling.folded(entries.keys)
  }

  func gitPath(of relativePath: String) -> String? {
    spelling.gitPath(of: relativePath, in: entries, folded: folded)
  }

  func badge(of relativePath: String) -> Badge? {
    if let path = gitPath(of: relativePath), let entry = entries[path] {
      if entry.isConflicted { return .conflicted }
      return (entry.unstaged ?? entry.staged).map(Badge.init)
    }
    let inside = untrackedDirectories.contains {
      relativePath == $0 || relativePath.hasPrefix($0 + "/")
    }
    return inside ? .untracked : nil
  }

  static func parse(_ data: Data, spelling: GitPathSpelling = .exact) -> GitStatus {
    var entries: [String: Entry] = [:]
    var versions: [String: IndexVersion] = [:]
    var directories: [String] = []
    var headers = BranchHeaders()
    for (token, original) in lines(data) {
      switch token.prefix(2) {
      case "# ":
        headers.read(token)
      case "1 ":
        if let line = ordinary(token) {
          entries[line.path] = merge(entries[line.path], line.entry)
          if line.entry.staged != nil { versions[line.path] = line.index }
        }
      case "2 ":
        if let original, let line = renamed(token, from: original) {
          entries[line.path] = merge(entries[line.path], line.entry)
          if line.entry.staged != nil { versions[line.path] = line.index }
          if line.entry.staged == .renamed { versions[original] = .absent }
        }
      case "u ":
        if let line = unmerged(token) {
          entries[line.path] = Entry(
            staged: .unmerged, unstaged: .unmerged, workingTree: line.workingTree, head: line.head)
        }
      case "? ":
        let path = String(token.dropFirst(2))
        if path.hasSuffix("/") {
          directories.append(String(path.dropLast()))
        } else {
          entries[path] = merge(
            entries[path], Entry(staged: nil, unstaged: .untracked, head: .absent))
        }
      default:
        break
      }
    }
    return GitStatus(
      entries: entries, untrackedDirectories: directories, branch: headers.branch,
      stagedVersions: versions, spelling: spelling)
  }

  private static func lines(_ data: Data) -> [(token: String, original: String?)] {
    var tokens = data.split(separator: 0, omittingEmptySubsequences: false)[...]
    var lines: [(token: String, original: String?)] = []
    while let bytes = tokens.popFirst() {
      guard bytes.prefix(2).elementsEqual("2 ".utf8) else {
        if let token = String(bytes: bytes, encoding: .utf8) { lines.append((token, nil)) }
        continue
      }
      guard let original = tokens.popFirst() else { break }
      if let token = String(bytes: bytes, encoding: .utf8),
        let original = String(bytes: original, encoding: .utf8)
      {
        lines.append((token, original))
      }
    }
    return lines
  }

  private static func merge(_ existing: Entry?, _ entry: Entry) -> Entry {
    guard let existing else { return entry }
    let isUntracked = { (entry: Entry) in entry.staged == nil && entry.unstaged == .untracked }
    let (tracked, untracked) = isUntracked(entry) ? (existing, entry) : (entry, existing)
    guard isUntracked(untracked) else { return entry }
    return Entry(
      staged: tracked.staged, unstaged: tracked.unstaged ?? .untracked,
      originalPath: tracked.originalPath,
      unstagedSubmodule: tracked.unstagedSubmodule,
      workingTree: untracked.workingTree,
      head: tracked.head)
  }

  private struct BranchHeaders {
    var oid: String?
    var head: String?
    var upstream: String?
    var divergence: Divergence?

    mutating func read(_ token: String) {
      let fields = token.split(separator: " ", maxSplits: 2)
      guard fields.count == 3 else { return }
      let value = String(fields[2])
      switch fields[1] {
      case "branch.oid": oid = value
      case "branch.head": head = value
      case "branch.upstream": upstream = value
      case "branch.ab":
        let counts = value.split(separator: " ")
        guard counts.count == 2, let ahead = Int(counts[0].dropFirst()),
          let behind = Int(counts[1].dropFirst())
        else { return }
        divergence = Divergence(ahead: ahead, behind: behind)
      default: break
      }
    }

    var branch: Branch? {
      guard let oid, let head else { return nil }
      return Branch(
        name: head == "(detached)" ? nil : head, commit: oid == "(initial)" ? nil : oid,
        upstream: upstream.map { Upstream(name: $0, divergence: divergence) })
    }
  }

  private struct Line {
    let path: String
    let entry: Entry
    let index: IndexVersion
  }

  private static func ordinary(_ token: String) -> Line? {
    let fields = token.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: false)
    guard fields.count == 9,
      let entry = pair(
        fields[1], sub: fields[2], head: fields[3], worktree: fields[5])
    else {
      return nil
    }
    return Line(
      path: String(fields[8]), entry: entry,
      index: IndexVersion(mode: fields[4], object: fields[7]))
  }

  private static func renamed(_ token: String, from original: String) -> Line? {
    let fields = token.split(separator: " ", maxSplits: 9, omittingEmptySubsequences: false)
    guard fields.count == 10,
      let entry = pair(
        fields[1], sub: fields[2], head: fields[3], worktree: fields[5])
    else { return nil }
    return Line(
      path: String(fields[9]),
      entry: Entry(
        staged: entry.staged, unstaged: entry.unstaged, originalPath: original,
        unstagedSubmodule: entry.unstagedSubmodule, workingTree: entry.workingTree,
        head: entry.head),
      index: IndexVersion(mode: fields[4], object: fields[7]))
  }

  private struct UnmergedLine {
    let path: String
    let workingTree: EntryKind
    let head: EntryKind
  }

  private static func unmerged(_ token: String) -> UnmergedLine? {
    let fields = token.split(separator: " ", maxSplits: 10, omittingEmptySubsequences: false)
    guard fields.count == 11 else { return nil }
    return UnmergedLine(
      path: String(fields[10]), workingTree: EntryKind(mode: fields[6]),
      head: EntryKind(mode: fields[4]))
  }

  private static func pair(
    _ xy: Substring, sub: Substring, head headMode: Substring, worktree mode: Substring
  ) -> Entry? {
    let chars = Array(xy)
    guard chars.count == 2 else { return nil }
    let unstaged = change(chars[1])
    let flags = Array(sub)
    let dirty = flags.count == 4 && (flags[2] == "M" || flags[3] == "U")
    let submodule: SubmoduleChange? =
      unstaged == .modified && flags.count == 4 && flags[0] == "S"
      ? (flags[1] == "C" ? .commit(dirty: dirty) : dirty ? .content : nil) : nil
    return Entry(
      staged: change(chars[0]), unstaged: unstaged, unstagedSubmodule: submodule,
      workingTree: EntryKind(mode: mode), head: EntryKind(mode: headMode))
  }

  private static func change(_ c: Character) -> Change? {
    switch c {
    case "M": return .modified
    case "A": return .added
    case "D": return .deleted
    case "R": return .renamed
    case "C": return .copied
    case "T": return .typeChanged
    case "U": return .unmerged
    default: return nil
    }
  }
}
