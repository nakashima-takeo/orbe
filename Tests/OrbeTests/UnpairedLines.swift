import OrbeEditorCore

@testable import Orbe

/// 対の無い行の対応で組む省略形——区間の並べ方と位置だけを確かめるテストが、区間の列から直に組む。
extension LayeredCorrespondence {
  init(unpaired segments: [DiffLayers.Segment]) {
    var (staged, unstaged) = ([LineHunk](), [LineHunk]())
    for segment in segments {
      switch segment.kind {
      case .staged: staged.append(LineHunk(old: segment.head, new: segment.index))
      case .unstaged: unstaged.append(LineHunk(old: segment.index, new: segment.worktree))
      case .overlap(let upper, let lower):
        staged += upper
        unstaged += lower
      }
    }
    self.init(
      segments: segments, staged: LineCorrespondence(hunks: staged),
      unstaged: LineCorrespondence(hunks: unstaged))
  }
}

extension EditorDiff.RowPlan {
  static func twoWay(hunks: [LineHunk], newSide: DiffRows.Side) -> Self {
    .twoWay(LineCorrespondence(hunks: hunks), newSide: newSide)
  }

  static func layered(segments: [DiffLayers.Segment], newSide: DiffRows.Side) -> Self {
    .layered(LayeredCorrespondence(unpaired: segments), newSide: newSide)
  }
}

extension DiffRows {
  static func inline(
    _ hunks: [LineHunk], new: Side, notes: Notes = Notes(), folds: [DiffFolds.Fold] = []
  ) -> SurfaceRows {
    inline(LineCorrespondence(hunks: hunks), new: new, notes: notes, folds: folds)
  }

  static func side(
    _ hunks: [LineHunk], old: Side, new: Side, notes: Notes = Notes(),
    folds: [DiffFolds.Fold] = []
  ) -> (left: SurfaceRows, right: SurfaceRows) {
    side(LineCorrespondence(hunks: hunks), old: old, new: new, notes: notes, folds: folds)
  }

  static func oldLines(
    from top: LineRow, runs: [ClosedRange<Int>], count: Int, _ hunks: [LineHunk]
  ) -> [ClosedRange<Int>] {
    oldLines(from: top, runs: runs, count: count, LineCorrespondence(hunks: hunks))
  }

  static func anchor(at top: LineRow, _ hunks: [LineHunk], side: Bool) -> Anchor {
    anchor(at: top, LineCorrespondence(hunks: hunks), side: side)
  }

  static func lineRow(of anchor: Anchor, _ hunks: [LineHunk], side: Bool) -> LineRow {
    lineRow(of: anchor, LineCorrespondence(hunks: hunks), side: side)
  }

  static func coveredLines(of range: DiffLineRange, _ hunks: [LineHunk]) -> (
    old: Range<Int>, new: Range<Int>
  ) {
    coveredLines(of: range, LineCorrespondence(hunks: hunks))
  }

  static func inlineLines(of range: DiffLineRange, _ hunks: [LineHunk]) -> (
    old: Range<Int>, new: Range<Int>
  ) {
    inlineLines(of: range, LineCorrespondence(hunks: hunks))
  }

  static func stagedInline(
    _ hunks: [LineHunk], new: Side, folds: [DiffFolds.Fold] = [], stage: DiffStage.Context
  ) -> StagedInline {
    stagedInline(LineCorrespondence(hunks: hunks), new: new, folds: folds, stage: stage)
  }

  static func stagedSide(
    _ hunks: [LineHunk], old: Side, new: Side, folds: [DiffFolds.Fold] = [],
    stage: DiffStage.Context
  ) -> StagedSide {
    stagedSide(LineCorrespondence(hunks: hunks), old: old, new: new, folds: folds, stage: stage)
  }
}
