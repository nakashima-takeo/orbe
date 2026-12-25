import OrbeEditorCore

struct LayeredCorrespondence: Equatable {
  let segments: [DiffLayers.Segment]
  let staged: LineCorrespondence
  let unstaged: LineCorrespondence
  let remainders: [DiffLayers.Segment]

  init(staged: LineComparison, unstaged: LineComparison, stagedIndexValidLimit: Int?) {
    self.init(
      segments: DiffLayers.merge(
        staged: staged.hunks, unstaged: unstaged.hunks,
        stagedIndexValidLimit: stagedIndexValidLimit),
      staged: LineCorrespondence(staged), unstaged: LineCorrespondence(unstaged))
  }

  init(
    segments: [DiffLayers.Segment], staged: LineCorrespondence, unstaged: LineCorrespondence
  ) {
    self.segments = segments
    self.staged = staged
    self.unstaged = unstaged
    remainders =
      staged.pairs.isEmpty && unstaged.pairs.isEmpty
      ? segments : segments.flatMap { Self.remainders(of: $0, staged, unstaged) }
  }

  private static func remainders(
    of segment: DiffLayers.Segment, _ staged: LineCorrespondence, _ unstaged: LineCorrespondence
  ) -> [DiffLayers.Segment] {
    let shifted = { (lines: Range<Int>, shift: Int) in
      (lines.lowerBound + shift)..<(lines.upperBound + shift)
    }
    switch segment.kind {
    case .staged:
      let shift = segment.worktree.lowerBound - segment.index.lowerBound
      return staged.remainders(of: LineHunk(old: segment.head, new: segment.index)).map {
        DiffLayers.Segment(
          head: $0.oldLines, index: $0.newLines, worktree: shifted($0.newLines, shift),
          kind: .staged)
      }
    case .unstaged:
      let shift = segment.head.lowerBound - segment.index.lowerBound
      return unstaged.remainders(of: LineHunk(old: segment.index, new: segment.worktree)).map {
        DiffLayers.Segment(
          head: shifted($0.oldLines, shift), index: $0.oldLines, worktree: $0.newLines,
          kind: .unstaged)
      }
    case .overlap(let upper, let lower):
      var rest = segment
      rest.kind = .overlap(
        staged: upper.flatMap(staged.remainders(of:)),
        unstaged: lower.flatMap(unstaged.remainders(of:)))
      return [rest]
    }
  }
}
