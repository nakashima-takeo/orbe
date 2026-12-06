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

/// 列の行の同一性（行の番号がずれても同じ行を指す）。
enum ScmRowID: Hashable {
  /// 先頭の「すべての変更」の行。
  case allChanges
  /// 区分の見出し。
  case section(ScmSection)
  /// 区分の中のファイルの行。
  case file(ScmSection, String)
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
  /// 2 区分をパスごとに 1 件へ合わせた列（パス順）。
  let all: [File]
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
  /// 一覧ごとのファイルの集合のハッシュ値（集合が同じなら同じ値。並びはいつもパス順なので、列のパスから作る）。一覧の
  /// ファイルの列を差し替えるかを main で比べるだけで決められるよう、組み立て（裏）で作る。
  private let stagedSetKey: Int
  private let changesSetKey: Int
  private let allSetKey: Int
  /// 変更のあるファイルの数（両方の区分に在るファイルは 1 と数える）。
  var count: Int { all.count }

  init(
    staged: [File], changes: [File], all: [File]? = nil, head: String?,
    stagedVersions: [String: GitStatus.IndexVersion]
  ) {
    self.staged = staged
    self.changes = changes
    let merged = all ?? Self.mergeAll(staged: staged, changes: changes)
    self.all = merged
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
    allSetKey = Self.setKey(of: merged)
  }

  static let empty = ScmChanges(staged: [], changes: [], all: [], head: nil, stagedVersions: [:])

  /// 一覧 `id` のファイルの集合のハッシュ値。
  func fileSetKey(for id: DiffListID) -> Int {
    switch id {
    case .allChanges: allSetKey
    case .section(.staged): stagedSetKey
    case .section(.changes): changesSetKey
    }
  }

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

  /// 合わせた列の、パス `path` のファイル（無ければ nil）。
  func file(inAll path: String) -> File? {
    index(inAll: path).map { all[$0] }
  }

  /// 区分 `section` の列での、パス `path` のファイルの位置（無ければ nil）。列はパス順なので、二分探索で引く（列は数万件に
  /// なりうる）。
  func index(in section: ScmSection, path: String) -> Int? {
    FileNameOrder.index(of: path, in: files(in: section), path: \.path)
  }

  /// 合わせた列での、パス `path` のファイルの位置（無ければ nil）。
  func index(inAll path: String) -> Int? {
    FileNameOrder.index(of: path, in: all, path: \.path)
  }

  private struct IndexedEntry {
    let key: FileNameOrder.PathKey
    let path: String
    let entry: GitStatus.Entry
  }

  /// status から 2 区分と合わせた列を作る（裏で呼ぶ）。
  static func build(_ status: GitStatus) -> ScmChanges {
    let entries = status.entries.compactMap { path, entry -> IndexedEntry? in
      guard entry.isConflicted || entry.staged != nil || entry.unstaged != nil else { return nil }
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

  /// パス順の 2 区分を突き合わせて重複のない列を作る。
  private static func mergeAll(staged: [File], changes: [File]) -> [File] {
    var result: [File] = []
    result.reserveCapacity(max(staged.count, changes.count))
    var i = 0
    var j = 0
    while i < staged.count && j < changes.count {
      let s = staged[i]
      let c = changes[j]
      if s.path == c.path {
        result.append(c)
        i += 1
        j += 1
      } else {
        let order = FileNameOrder.comparePaths(
          FileNameOrder.PathKey(s.path), FileNameOrder.PathKey(c.path))
        if order == .orderedAscending || (order == .orderedSame && s.path < c.path) {
          result.append(s)
          i += 1
        } else {
          result.append(c)
          j += 1
        }
      }
    }
    if i < staged.count { result.append(contentsOf: staged[i...]) }
    if j < changes.count { result.append(contentsOf: changes[j...]) }
    return result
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
