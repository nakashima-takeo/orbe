import Foundation

/// 差分の行数——観測者が関心を申告した差分（開いている Changes の diff のファイル。本体に出していない間も含む）に
/// ついて、git が数えた追加と削除の行数を読む。status の取り直しが済むたびに読み直す（監視の知らせのたびに status を
/// 取り直すので、保存・ステージ・コミットでディスクと index が変われば付いてくる。保存していない編集は数に入らない）。
/// 読みは 1 本ずつで、読んでいる間に来た要求は「終わったらもう 1 回」に畳む。読めなかった差分は前の数を残す。
extension RootFiles {
  /// 行数を数える差分——パス `path` の、作業ツリー（index ↔ 作業ツリー）かステージ済み（HEAD ↔ index）の差分。
  struct CountedDiff: Hashable {
    let path: String
    let staged: Bool
  }

  /// 数えた行数（SwiftUI の見出しが観測する）。まだ数えていない差分は持たない。
  @MainActor @Observable
  final class LineCounts {
    private(set) var values: [CountedDiff: GitLineCounts] = [:]
    @ObservationIgnored fileprivate var isReading = false
    @ObservationIgnored fileprivate var again = false

    subscript(_ diff: CountedDiff) -> GitLineCounts? { values[diff] }

    /// 関心から外れた差分の数を捨てる。
    func keep(_ wanted: Set<CountedDiff>) {
      guard values.keys.contains(where: { !wanted.contains($0) }) else { return }
      values = values.filter { wanted.contains($0.key) }
    }

    fileprivate func set(_ counts: GitLineCounts, of diff: CountedDiff) {
      if values[diff] != counts { values[diff] = counts }
    }
  }

  /// 関心のある差分の行数を読み直す（git 管理下で、status が届いた後だけ）。
  func requestLineCountsRefresh() {
    guard repo != nil, status != nil, !countedDiffs.isEmpty else { return }
    if lineCounts.isReading {
      lineCounts.again = true
      return
    }
    lineCounts.isReading = true
    readLineCounts(Array(countedDiffs)[...])
  }

  private func readLineCounts(_ pending: ArraySlice<CountedDiff>) {
    guard let repo, let status, let next = pending.first else {
      lineCounts.isReading = false
      if lineCounts.again {
        lineCounts.again = false
        requestLineCountsRefresh()
      }
      return
    }
    repo.lineCounts(of: next.path, in: Self.fileDiff(next, status)) { [weak self] counts in
      guard let self else { return }
      if let counts, countedDiffs.contains(next) { lineCounts.set(counts, of: next) }
      readLineCounts(pending.dropFirst())
    }
  }

  /// 差分 `diff` を git に数えさせる形——ステージ済みの rename は元のパスと比べ、未追跡のファイルは空と比べる。
  private static func fileDiff(_ diff: CountedDiff, _ status: GitStatus) -> GitFileDiff {
    let entry = status.entries[diff.path]
    if diff.staged { return .staged(originalPath: entry?.originalPath) }
    return entry?.unstaged == .untracked ? .untracked : .workingTree
  }
}
