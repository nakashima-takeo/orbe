import Foundation
import OrbeEditorCore

/// 3 版（HEAD・index・作業ツリー）の 2 つの行差分（`HEAD → index` と `index → 作業ツリー`）を、
/// 昇順・非重複の区間列（ステージ済みのみ／未ステージのみ／重なり）へ分解する純関数。
enum DiffLayers {
  struct Segment: Equatable {
    var head: Range<Int>
    var index: Range<Int>
    var worktree: Range<Int>
    var kind: Kind
  }

  enum Kind: Equatable {
    case staged
    case unstaged
    case overlap(staged: [LineHunk], unstaged: [LineHunk])
  }

  /// ステージ済み行差分 `staged`（`HEAD → index`）と未ステージ行差分 `unstaged`（`index → 作業ツリー`）を
  /// O(|staged| + |unstaged|) で分解する。
  /// `HEAD` 不在時の `index` 有効行上限 `stagedIndexValidLimit`（末尾 `\n` センチネル行を除いた行数）を与えると、
  /// センチネル行だけの単独 `.staged` セグメントや上段ステージ済みハンクを切り出さず直前の有効行とまとめる。
  static func merge(
    staged: [LineHunk], unstaged: [LineHunk], stagedIndexValidLimit: Int? = nil
  ) -> [Segment] {
    var merger = Merger(
      staged: splitPureAdditions(staged, by: unstaged, indexValidLimit: stagedIndexValidLimit),
      unstaged: unstaged)
    return merger.run()
  }

  /// 純粋追加ハンク（`HEAD` 側が空で `index` 側が非空）を、その厳密内部に掛かる未ステージハンクの端点で分割する。
  /// 新規ファイル（`AM`）や新規追加ブロックで手元編集が重なった行だけを `.overlap` にし、触っていない行を `.staged` のまま保つ。
  private static func splitPureAdditions(
    _ staged: [LineHunk], by unstaged: [LineHunk], indexValidLimit: Int?
  ) -> [LineHunk] {
    guard !staged.isEmpty, !unstaged.isEmpty else { return staged }
    var result: [LineHunk] = []
    result.reserveCapacity(staged.count)
    var ui = 0
    for hunk in staged {
      guard hunk.oldLines.isEmpty, !hunk.newLines.isEmpty else {
        result.append(hunk)
        continue
      }
      let range = hunk.newLines
      // 片側不在の末尾改行センチネル領域（sentinelLimit..<upperBound）だけを独立片にしないための境界。
      let sentinelLimit: Int? =
        if let limit = indexValidLimit, range.lowerBound < limit, limit < range.upperBound {
          limit
        } else {
          nil
        }
      let upperLimit = sentinelLimit ?? range.upperBound
      while ui < unstaged.count, unstaged[ui].oldLines.upperBound <= range.lowerBound {
        ui += 1
      }
      var cursor = range.lowerBound
      var k = ui
      while k < unstaged.count, unstaged[k].oldLines.lowerBound < range.upperBound {
        let uRange = unstaged[k].oldLines
        let lowerCut = sentinelLimit.map { min(uRange.lowerBound, $0 - 1) } ?? uRange.lowerBound
        if lowerCut > cursor {
          result.append(LineHunk(old: hunk.oldLines, new: cursor..<lowerCut))
          cursor = lowerCut
        }
        if uRange.upperBound < upperLimit, uRange.upperBound > cursor {
          result.append(LineHunk(old: hunk.oldLines, new: cursor..<uRange.upperBound))
          cursor = uRange.upperBound
        }
        if uRange.upperBound <= range.upperBound { ui = k + 1 }
        k += 1
      }
      result.append(LineHunk(old: hunk.oldLines, new: cursor..<range.upperBound))
    }
    return result
  }

  /// index 座標の 2 区間が重なるか。端が接するだけの隣接ハンクは重ならない。
  private static func overlaps(_ p: Range<Int>, _ q: Range<Int>) -> Bool {
    if p.isEmpty && q.isEmpty { return p.lowerBound == q.lowerBound }
    if p.isEmpty { return q.lowerBound < p.lowerBound && p.lowerBound < q.upperBound }
    if q.isEmpty { return p.lowerBound < q.lowerBound && q.lowerBound < p.upperBound }
    return max(p.lowerBound, q.lowerBound) < min(p.upperBound, q.upperBound)
  }

  /// 非重なりの 2 区間のうち `p` が先か（開始位置が等しければ、行の手前の境である空区間が先）。
  private static func stagedComesFirst(_ p: Range<Int>, _ q: Range<Int>) -> Bool {
    p.lowerBound != q.lowerBound ? p.lowerBound < q.lowerBound : p.isEmpty
  }

  private static func union(_ p: Range<Int>, _ q: Range<Int>) -> Range<Int> {
    min(p.lowerBound, q.lowerBound)..<max(p.upperBound, q.upperBound)
  }

  private struct Merger {
    let staged: [LineHunk]
    let unstaged: [LineHunk]
    var si = 0
    var ui = 0
    var headOffset = 0
    var worktreeOffset = 0

    mutating func run() -> [Segment] {
      var segments: [Segment] = []
      segments.reserveCapacity(staged.count + unstaged.count)
      while si < staged.count && ui < unstaged.count {
        let a = staged[si]
        let b = unstaged[ui]
        if DiffLayers.overlaps(a.newLines, b.oldLines) {
          segments.append(collectOverlap())
        } else if DiffLayers.stagedComesFirst(a.newLines, b.oldLines) {
          segments.append(takeStaged())
        } else {
          segments.append(takeUnstaged())
        }
      }
      while si < staged.count { segments.append(takeStaged()) }
      while ui < unstaged.count { segments.append(takeUnstaged()) }
      return segments
    }

    private mutating func takeStaged() -> Segment {
      let hunk = staged[si]
      si += 1
      let index = hunk.newLines
      let segment = Segment(
        head: hunk.oldLines, index: index,
        worktree: (index.lowerBound + worktreeOffset)..<(index.upperBound + worktreeOffset),
        kind: .staged)
      headOffset = hunk.oldLines.upperBound - hunk.newLines.upperBound
      return segment
    }

    private mutating func takeUnstaged() -> Segment {
      let hunk = unstaged[ui]
      ui += 1
      let index = hunk.oldLines
      let segment = Segment(
        head: (index.lowerBound + headOffset)..<(index.upperBound + headOffset), index: index,
        worktree: hunk.newLines, kind: .unstaged)
      worktreeOffset = hunk.newLines.upperBound - hunk.oldLines.upperBound
      return segment
    }

    /// 先頭の重なる 2 ハンクから推移閉包で 1 つの `.overlap` 区間をまとめる。
    private mutating func collectOverlap() -> Segment {
      let firstS = staged[si]
      let firstU = unstaged[ui]
      var groupIndex = DiffLayers.union(firstS.newLines, firstU.oldLines)
      var groupStaged = [firstS]
      var groupUnstaged = [firstU]
      si += 1
      ui += 1
      while true {
        var extended = false
        while si < staged.count, DiffLayers.overlaps(staged[si].newLines, groupIndex) {
          groupIndex = DiffLayers.union(groupIndex, staged[si].newLines)
          groupStaged.append(staged[si])
          si += 1
          extended = true
        }
        while ui < unstaged.count, DiffLayers.overlaps(unstaged[ui].oldLines, groupIndex) {
          groupIndex = DiffLayers.union(groupIndex, unstaged[ui].oldLines)
          groupUnstaged.append(unstaged[ui])
          ui += 1
          extended = true
        }
        if !extended { break }
      }
      let headStart = groupIndex.lowerBound + headOffset
      let worktreeStart = groupIndex.lowerBound + worktreeOffset
      if let lastS = groupStaged.last {
        headOffset = lastS.oldLines.upperBound - lastS.newLines.upperBound
      }
      if let lastU = groupUnstaged.last {
        worktreeOffset = lastU.newLines.upperBound - lastU.oldLines.upperBound
      }
      return Segment(
        head: headStart..<(groupIndex.upperBound + headOffset), index: groupIndex,
        worktree: worktreeStart..<(groupIndex.upperBound + worktreeOffset),
        kind: .overlap(staged: groupStaged, unstaged: groupUnstaged))
    }
  }
}
