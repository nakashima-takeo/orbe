import Foundation
import OrbeEditorCore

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
    case allChanges(count: Int)
    case header(ScmSection, count: Int, bulk: Bulk)
    case file(ScmSection, ScmChanges.File)
    case note(ScmSection, Note)
  }

  let items: [Item]
  /// 選べる行（「すべての変更」・区分の見出し・ファイルの行）の位置（注記の行は選べないので入れない）。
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

  /// 行の高さ。「すべての変更」は下の間隔 3 を含み、区分の見出しは上下の間隔（ステージ済みは下 1、変更は上 7・下 1）を含む。
  static func height(of item: Item) -> CGFloat {
    switch item {
    case .allChanges:
      Theme.Layout.editorRow + Theme.Layout.editorScmAllGap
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
    items.reserveCapacity(changes.staged.count + changes.changes.count + 5)
    index[.allChanges] = 0
    items.append(.allChanges(count: changes.count))
    let bulk = Bulk(changes)
    for section in ScmSection.allCases {
      let files = changes.files(in: section)
      index[.section(section)] = items.count
      items.append(.header(section, count: files.count, bulk: bulk))
      let start = items.count
      for file in files where filter.isEmpty || file.path.localizedCaseInsensitiveContains(filter) {
        index[.file(section, file.path)] = items.count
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
    case .allChanges: return .allChanges
    case .header(let section, _, _): return .section(section)
    case .file(let section, let file): return .file(section, file.path)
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
