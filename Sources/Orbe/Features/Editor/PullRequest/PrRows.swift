import Foundation

/// PR のパネルの変更ファイルの列の行の同一性（行の番号がずれても同じ行を指す）。
enum PrRowID: Hashable {
  /// 先頭の「概要」の行。
  case overview
  /// ツリーのフォルダの行（根からの相対パス）。連なりの行は、どの段のパスでもその行を指す。
  case folder(String)
  /// 変更ファイルの行（根からの相対パス）。
  case file(String)
}

/// 変更ファイルの絞り込みの条件（3 つは重ねて効く）。
struct PrFilter: Equatable {
  /// 名前（パスの最後の段）に含む字。大小を区別しない。空なら掛けない。
  var text = ""
  /// 確認済みでないファイルだけ。
  var unviewedOnly = false
  /// 今の diff に置けるスレッドのコメントがあるファイルだけ。
  var commentedOnly = false

  /// どれかの条件が効いている。
  var isActive: Bool { !text.isEmpty || unviewedOnly || commentedOnly }
}

/// PR のパネルの変更ファイルの列の行の組——先頭の「概要」の行と、変更ファイルのツリーかリスト。行は PR の中身・ツリーか
/// リストか・フォルダの開閉・絞り込みで決まる（確認済みとコメントの数は、絞り込みの条件に使うときだけ元になる。描くときは
/// PR ごとの状態から読む）。ツリーは、1 つしか子の無いフォルダの連なりを 1 行にまとめる。
struct PrLayout {
  enum Item: Equatable {
    case overview
    /// フォルダの行——いちばん深いフォルダのパス・連なりの段の名前（上から）・字下げ・開いているか・配下のファイルのパス。
    case folder(path: String, names: [String], depth: Int, isOpen: Bool, files: [String])
    /// ファイル（パス・変化の種類・字下げ）。
    case file(path: String, change: GitHubPullRequestContent.Change, depth: Int)
  }

  static let empty = PrLayout(items: [], matchCount: 0)

  let items: [Item]
  /// 絞り込みの条件に合ったファイルの数（残したファイルとフォルダの開閉に依らない）。
  let matchCount: Int
  /// 同一性 → 行。連なりの行は、覆っているどの段のパスからも引ける。
  let index: [PrRowID: Int]
  /// 変更ファイルの行（「概要」の行の下のフォルダとファイル）の番号。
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

  /// 行 `row` の同一性（フォルダの行は、いちばん深いフォルダのパス）。
  func id(at row: Int) -> PrRowID {
    switch items[row] {
    case .overview: .overview
    case .folder(let path, _, _, _, _): .folder(path)
    case .file(let path, _, _): .file(path)
    }
  }

  /// 行 `row` の字下げ（「概要」の行は 0）。
  func depth(at row: Int) -> Int {
    switch items[row] {
    case .overview: 0
    case .folder(_, _, let depth, _, _), .file(_, _, let depth): depth
    }
  }

  /// 選ばれていた行 `selection` が、組み直した後のこの組に無い。畳んで隠れたなら、見えている祖先のうち一番深いフォルダの
  /// 行を返す。フォルダの行が消えて配下のファイルが見えている（ツリーからリストへ切り替えた）なら、配下の最初のファイルを
  /// 返す——見ていた場所の近くに残す。そのほかで消えたなら（PR の中身から外れた・絞り込みで外れた）、前の組 `previous` の
  /// 変更ファイルの行の中の同じ位置の行（無ければ最後の行）を返す。変更ファイルの行が無ければ nil。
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

  /// 行 `row` の親の行（覆っている段を除いた、いちばん近い祖先のフォルダの行。いちばん上の段なら nil）。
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

  /// パス `path`（フォルダかファイル）の祖先のフォルダ（深い順）。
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

  /// 連なりの行が覆うフォルダのパス（浅い順。いちばん深いパス `path` から `levels` 段）。
  static func coveredPaths(_ path: String, levels: Int) -> [String] {
    var paths = [path]
    var directory = path
    for _ in 1..<max(1, levels) {
      directory = (directory as NSString).deletingLastPathComponent
      paths.append(directory)
    }
    return paths.reversed()
  }

  /// 中身の変更ファイル `ordered`（ツリーかリストの並び）の行を組む。先頭に「概要」の行を置く。`keep` に合うファイル
  /// （絞り込みに依らずに残すファイル）と、`matches` に合うファイルだけを置く。ツリーならフォルダの行を挟み、1 つしか子の
  /// 無いフォルダの連なりを 1 行にまとめる（連なりは、置くファイルで決まる）。`isClosed` は、フォルダのパスが畳まれているか。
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

  /// ツリーの並び `ordered` に、フォルダの行を挟む。フォルダの配下のファイルは並びの中で続くので、前のファイルとの共通の
  /// 行より深い行に入るたびに、その行を置く。閉じた行の中の行は置かない。
  private static func tree(
    _ ordered: [GitHubPullRequestContent.File], isClosed: (String) -> Bool
  ) -> [Item] {
    let links = chainLinks(ordered)
    var items: [Item] = []
    var stack: [String] = []
    /// 閉じた行の中にいる間の、その閉じた行までの段の数。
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

  /// 連なりの途中の段になるフォルダ——直下にファイルが無く、子のフォルダがちょうど 1 つのフォルダのパス。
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

  /// ファイル `path` の上に並ぶフォルダの行（浅い順に、いちばん深いパスと連なりの段の名前）。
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
