import Foundation
import OrbeEditorCore

/// 変更ファイルの区分——「ステージ済み」（index に入れた変更）と「変更」（まだステージしていない変更）。
enum ScmSection: Hashable, CaseIterable {
  case staged
  case changes

  /// この区分の差分の種類（ステージ済みは HEAD と index、変更は index と作業ツリー）。
  var diffKind: EditorDiff.Kind { self == .staged ? .staged : .workingTree }

  /// 差分の種類 `kind` に当たる区分（すべての変更・PR の差分は nil）。
  init?(_ kind: EditorDiff.Kind) {
    switch kind {
    case .staged: self = .staged
    case .workingTree: self = .changes
    case .allChanges, .pullRequest: return nil
    }
  }

  /// もう一方の区分。
  var other: ScmSection { self == .staged ? .changes : .staged }
}

/// 列の行の同一性（行の番号がずれても同じ行を指す）。区分の見出しは `path` が nil。
struct ScmRowID: Hashable {
  let section: ScmSection
  let path: String?
}

/// status の 2 区分——「ステージ済み」（index 側の変化。競合は含めない）と「変更」（作業ツリー側の変化と競合）。
/// 同じファイルが両方に出ることがある（ステージした後に編集した・`.gitignore` に当たらないファイルを `git rm --cached`
/// した）。並びはパス順（`FileNameOrder` のパスの比べ方。区切りごとに名前を比べ、同じ階層ではファイルが先）。status は
/// 数万エントリになりうるので、裏で作る。
struct ScmChanges {
  struct File: Equatable {
    /// 操作に渡す行（rename なら元パスも）。
    let row: GitStatus.Row
    /// その区分の変化の印（追加 A・削除 D・未追跡 U・競合 C、ほか M）。
    let badge: GitStatus.Badge
    /// status が作業ツリーにファイルとして在ると言う（「ファイルを開く」が押せる。無いパスとサブモジュールは開けない）。
    /// `.gitignore` に当たるファイルを `git rm --cached` した行は、status に作業ツリー側の行（`?`）が出ないので、在っても
    /// 開けない。
    let opensAsFile: Bool
    /// 「変更」の行の破棄で、行のパスがゴミ箱へ移る（戻せる）。偽なら index の版へ戻す（戻せないので確かめる）。規則は
    /// `GitStatus.Entry.discardMovesToTrash`（`GitRepo.discard` と同じ）から写す。rename の元パスは戻す側。
    let discardMovesToTrash: Bool
    /// サブモジュールのままの変化なら、その変わり方。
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
    /// 「変更」の行のステージで git が何か変える（中身だけ変わったサブモジュールは add しても何も変わらない）。
    var canStage: Bool { submodule != .content }
    /// 「変更」の行の破棄で git が何か変える（競合は破棄しない。サブモジュールのままの変化は restore しても何も変わらない）。
    var canDiscard: Bool { !isConflicted && submodule == nil }
  }

  let staged: [File]
  let changes: [File]
  /// 「変更」のうち、すべてステージ・ステージ済みが無いときのコミットに入る行——競合と、ステージできない行を除く。
  let committable: [File]
  /// 「変更」のうち、すべて破棄に入る行（破棄できる行）。
  let discardable: [File]
  /// 2 区分を作った status の HEAD（nil = 初回コミット前）。ステージ済みの区分はこれとの差。
  let head: String?
  /// ステージ済みの区分が見せている index の版（rename は元パスも。→ `GitStatus.stagedVersions`）。
  let stagedVersions: [String: GitStatus.IndexVersion]
  /// ステージ済みの中身の鍵——`head` と `stagedVersions` のハッシュ（ステージ済みの変更の追加・削除の行数は、この 2 つだけで
  /// 決まる）。ステージ済みが空なら nil。数万件の辞書を main で比べないよう、組み立て（裏）で作る。
  let stagedKey: Int?
  /// 区分ごとのファイルの集合のハッシュ値（集合が同じなら同じ値。並びはいつもパス順なので、列のパスから作る）。区分の一覧の
  /// ファイルの列を差し替えるかを main で比べるだけで決められるよう、組み立て（裏）で作る。
  let fileSetKeys: [ScmSection: Int]
  /// 変更のあるファイルの数（両方の区分に在るファイルは 1 と数える）。
  let count: Int

  init(
    staged: [File], changes: [File], head: String?,
    stagedVersions: [String: GitStatus.IndexVersion]
  ) {
    self.staged = staged
    self.changes = changes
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
    var keys: [ScmSection: Int] = [:]
    for (section, files) in [(ScmSection.staged, staged), (.changes, changes)] {
      var hasher = Hasher()
      for file in files { hasher.combine(file.path) }
      keys[section] = hasher.finalize()
    }
    fileSetKeys = keys
    let shorter = staged.count < changes.count ? staged : changes
    let longer = staged.count < changes.count ? changes : staged
    let paths = Set(shorter.map(\.path))
    count = longer.count + paths.count - longer.reduce(0) { $0 + (paths.contains($1.path) ? 1 : 0) }
  }

  static let empty = ScmChanges(staged: [], changes: [], head: nil, stagedVersions: [:])

  func files(in section: ScmSection) -> [File] {
    switch section {
    case .staged: staged
    case .changes: changes
    }
  }

  /// 区分 `section` の、パス `path` のファイル（無ければ nil）。
  func file(in section: ScmSection, path: String) -> File? {
    index(in: section, path: path).map { files(in: section)[$0] }
  }

  /// 区分 `section` の列での、パス `path` のファイルの位置（無ければ nil）。列はパス順なので、二分探索で引く（列は数万件に
  /// なりうる）。
  func index(in section: ScmSection, path: String) -> Int? {
    FileNameOrder.index(of: path, in: files(in: section), path: \.path)
  }

  /// status から 2 区分を作る（裏で呼ぶ）。
  static func build(_ status: GitStatus) -> ScmChanges {
    var staged: [(FileNameOrder.PathKey, File)] = []
    var changes: [(FileNameOrder.PathKey, File)] = []
    for (path, entry) in status.entries {
      let row = GitStatus.Row(path: path, originalPath: entry.originalPath)
      let opens = entry.workingTree == .file
      let key = FileNameOrder.PathKey(path)
      if entry.isConflicted {
        changes.append(
          (
            key,
            File(row: row, badge: .conflicted, opensAsFile: opens, discardMovesToTrash: false)
          ))
        continue
      }
      if let change = entry.staged {
        staged.append(
          (
            key,
            File(row: row, badge: .init(change), opensAsFile: opens, discardMovesToTrash: false)
          ))
      }
      if let change = entry.unstaged {
        changes.append(
          (
            key,
            File(
              row: row, badge: .init(change), opensAsFile: opens,
              discardMovesToTrash: entry.discardMovesToTrash, submodule: entry.unstagedSubmodule)
          ))
      }
    }
    let ordered = { (files: [(FileNameOrder.PathKey, File)]) in
      files.sorted { FileNameOrder.comparePaths($0.0, $1.0) == .orderedAscending }.map(\.1)
    }
    return ScmChanges(
      staged: ordered(staged), changes: ordered(changes), head: status.branch?.commit,
      stagedVersions: status.stagedVersions)
  }

  /// 件数だけ（パネルを出していない間。並べ替えない）。変更のあるファイルの数で、両方の区分に在るファイルは 1 と数える。
  static func count(_ status: GitStatus) -> Int {
    status.entries.values.reduce(0) { count, entry in
      count + (entry.isConflicted || entry.staged != nil || entry.unstaged != nil ? 1 : 0)
    }
  }
}

extension FileNameOrder {
  /// パス順（`comparePaths`）に並んだ `items` のうち、パスが `path` の要素の位置（無ければ nil）。二分探索で引く。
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

/// グラフの先頭のブランチの行の中身。
struct ScmBranch: Equatable {
  /// ブランチ名（detached なら HEAD の短い sha。初回コミット前の detached は無い）。
  let label: String
  /// 先行/遅れ（upstream があり数が分かるときだけ）。
  let divergence: GitStatus.Divergence?

  init?(_ branch: GitStatus.Branch?) {
    guard let branch else { return nil }
    if let name = branch.name {
      label = name
    } else if let commit = branch.commit {
      label = String(commit.prefix(7))
    } else {
      return nil
    }
    divergence = branch.upstream?.divergence
  }
}

/// 変更の列の行の組——行の列・行の同一性の索引。区分の中身か絞り込みの文字列が変わるたびに裏で 1 つの値として作り、main で
/// 差し替える（行の数が数万でも、main の仕事は差し替えだけ）。区分の見出しは、ファイルが 0 でも 2 つとも出す。ファイルの行は、
/// ルートからの相対のパスが絞り込みの文字列を大文字と小文字を区別せずに含むものだけ（空なら全部）。ファイルの行が 1 つも無い
/// 区分は、見出しの下に注記の行を 1 つ出す。見出しの件数と一括操作の押せる・押せないは区分の中身で決め、絞り込みに依らない。
struct ScmLayout {
  /// 区分の見出しの一括操作に入るファイルがあるか。
  struct Bulk: Equatable {
    let canUnstageAll: Bool
    let canStageAll: Bool
    let canDiscardAll: Bool

    init(_ changes: ScmChanges) {
      canUnstageAll = !changes.staged.isEmpty
      canStageAll = !changes.committable.isEmpty
      canDiscardAll = !changes.discardable.isEmpty
    }

    init(canUnstageAll: Bool, canStageAll: Bool, canDiscardAll: Bool) {
      self.canUnstageAll = canUnstageAll
      self.canStageAll = canStageAll
      self.canDiscardAll = canDiscardAll
    }
  }

  /// 注記の行の中身。
  enum Note: Equatable {
    /// 区分にファイルが無い。
    case empty
    /// 絞り込みに合うファイルが無い。
    case noMatches
  }

  enum Item: Equatable {
    case header(ScmSection, count: Int, bulk: Bulk)
    case file(ScmSection, ScmChanges.File)
    case note(ScmSection, Note)
  }

  let items: [Item]
  /// 区分の見出しとファイルの行の位置（注記の行は選べないので入れない）。
  let index: [ScmRowID: Int]
  /// 区分ごとのファイルの行の範囲（見出しと注記の行は含まない）。
  let fileRanges: [ScmSection: Range<Int>]
  /// 行の並びの寸法（列が読み直すたびに作らない）。
  let metrics: RowListMetrics

  static let empty = ScmLayout(items: [], index: [:], fileRanges: [:])

  init(items: [Item], index: [ScmRowID: Int], fileRanges: [ScmSection: Range<Int>]) {
    self.items = items
    self.index = index
    self.fileRanges = fileRanges
    metrics = RowListMetrics(
      heights: items.map(Self.height), fallback: Theme.Layout.editorRow)
  }

  /// 行の高さ。区分の見出しは、上下の間隔（ステージ済みは下 1、変更は上 7・下 1）を含む。
  static func height(of item: Item) -> CGFloat {
    switch item {
    case .header(let section, _, _):
      Theme.Layout.editorScmSectionHead + Theme.Layout.editorScmSectionGap
        + (section == .changes ? Theme.Layout.editorScmSectionSpace : 0)
    case .file: Theme.Layout.editorRow
    case .note: Theme.Layout.editorScmNote
    }
  }

  /// 行を作る（裏で呼ぶ）。
  static func build(_ changes: ScmChanges, filter: String) -> ScmLayout {
    var items: [Item] = []
    var index: [ScmRowID: Int] = [:]
    var ranges: [ScmSection: Range<Int>] = [:]
    items.reserveCapacity(changes.staged.count + changes.changes.count + 4)
    let bulk = Bulk(changes)
    for section in ScmSection.allCases {
      let files = changes.files(in: section)
      index[ScmRowID(section: section, path: nil)] = items.count
      items.append(.header(section, count: files.count, bulk: bulk))
      let start = items.count
      for file in files where filter.isEmpty || file.path.localizedCaseInsensitiveContains(filter) {
        index[ScmRowID(section: section, path: file.path)] = items.count
        items.append(.file(section, file))
      }
      ranges[section] = start..<items.count
      if items.count == start { items.append(.note(section, files.isEmpty ? .empty : .noMatches)) }
    }
    return ScmLayout(items: items, index: index, fileRanges: ranges)
  }

  /// 区分 `section` のファイルの行のうち `offset` 番目の位置に来る行（範囲の外なら最後の行）。`skipped` の行は数えない——その行が
  /// 抜けた後の並びで引く。区分に行が無ければ nil。押した行が区分から抜けたときに、次に指す行（同じ区分のその位置の行、無ければ
  /// 前の行）。
  func fileID(in section: ScmSection, at offset: Int, skipping skipped: Int? = nil) -> ScmRowID? {
    guard let range = fileRanges[section] else { return nil }
    let skips = skipped.map(range.contains) ?? false
    let count = range.count - (skips ? 1 : 0)
    guard count > 0 else { return nil }
    var row = range.lowerBound + min(max(0, offset), count - 1)
    if skips, let skipped, row >= skipped { row += 1 }
    return id(at: row)
  }

  /// ファイルの行 `row` の部品を押した後に留める行（押した行と、それが抜けた後に同じ位置へ来る行。区分に他の行が無ければ
  /// 後継なし——押し続けの守りのために錨は返す）。
  func anchor(pressing row: Int, in section: ScmSection) -> RowListAnchor<ScmRowID>? {
    guard let pressed = id(at: row), let range = fileRanges[section] else { return nil }
    return RowListAnchor(
      pressed: pressed,
      successor: fileID(in: section, at: row - range.lowerBound, skipping: row))
  }

  /// 行 `row` の同一性（範囲の外と注記の行は nil）。
  func id(at row: Int) -> ScmRowID? {
    guard row >= 0, row < items.count else { return nil }
    switch items[row] {
    case .header(let section, _, _): return ScmRowID(section: section, path: nil)
    case .file(let section, let file): return ScmRowID(section: section, path: file.path)
    case .note: return nil
    }
  }
}

/// グラフの列の行の組——先頭のブランチの行・コミット・さらに表示。ブランチが無ければ空（グラフのタブに行を出さない）。高々数百行
/// なので、グラフかブランチが変わった時点で main で作る（変更の組の裏の組み立てには相乗りしない——グラフだけの変化で
/// 数万行の変更の組を作り直さない）。
struct ScmGraphLayout: Equatable {
  enum Item: Equatable {
    case branch(ScmBranch)
    /// コミット（`isFirst` / `isLast` は縦の線の端）。
    case commit(GitGraphCommit, isFirst: Bool, isLast: Bool)
    case more
  }

  let items: [Item]

  static let empty = ScmGraphLayout(items: [])

  static func build(branch: ScmBranch?, graph: GitCommitGraph?) -> ScmGraphLayout {
    guard let branch else { return .empty }
    let commits = graph?.commits ?? []
    var items: [Item] = [.branch(branch)]
    for (offset, commit) in commits.enumerated() {
      items.append(.commit(commit, isFirst: offset == 0, isLast: offset == commits.count - 1))
    }
    if graph?.hasMore == true { items.append(.more) }
    return ScmGraphLayout(items: items)
  }
}
