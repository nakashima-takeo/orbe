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
