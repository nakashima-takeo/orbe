import OrbeEditorCore

/// 並列の左右の面で地を濃くする、変わった字の範囲を、行の対と区間から作る純関数。左の面には対の古い側を「消えた字」、右の面
/// には新しい側を「増えた字」として置く。並びには依らず、範囲は文書の行と、差し込んだ行が指す index の行で引く。
extension DiffRows {
  /// 並列の左右の面の範囲。
  struct SideCharacters {
    var left = SurfaceCharacters()
    var right = SurfaceCharacters()
  }

  /// 3 層の 2 つの比べの対。
  struct LayeredPairs {
    /// HEAD → index。
    var staged = LinePairs()
    /// index → 作業ツリー。
    var unstaged = LinePairs()
    /// `staged` の新しい側を、作業ツリーの行へ移したもの（未ステージの変更が掛かる行の対は無い）。
    var stagedInWorktree = LinePairs()
  }

  static func sideCharacters(_ pairs: LinePairs) -> SideCharacters {
    var made = SideCharacters()
    made.left.document.append(pairs, .old, style: DiffStyle.removedCharacters)
    made.right.document.append(pairs, .new, style: DiffStyle.addedCharacters)
    return made
  }

  /// 3 層の並列——左の面の文書は HEAD、右の面の文書は作業ツリーで、重なりの上段の右と下段の左は、index の行を指す
  /// 差し込んだ行。
  static func layeredSideCharacters(
    _ segments: [DiffLayers.Segment], _ pairs: LayeredPairs
  ) -> SideCharacters {
    var made = SideCharacters()
    var index = (left: SurfaceCharacters.Rows(), right: SurfaceCharacters.Rows())
    for segment in segments {
      switch segment.kind {
      case .staged:
        made.left.document.append(
          pairs.staged, .old, in: segment.head, style: DiffStyle.removedCharacters)
        made.right.document.append(
          pairs.stagedInWorktree, .new, in: segment.worktree, style: DiffStyle.addedCharacters)
      case .unstaged:
        made.left.document.append(
          pairs.unstaged, .old, in: segment.index,
          movedBy: segment.head.lowerBound - segment.index.lowerBound,
          style: DiffStyle.removedCharacters)
        made.right.document.append(
          pairs.unstaged, .new, in: segment.worktree, style: DiffStyle.addedCharacters)
      case .overlap:
        made.left.document.append(
          pairs.staged, .old, in: segment.head, style: DiffStyle.removedCharacters)
        index.right.append(
          pairs.staged, .new, in: segment.index, style: DiffStyle.addedCharacters)
        index.left.append(
          pairs.unstaged, .old, in: segment.index, style: DiffStyle.removedCharacters)
        made.right.document.append(
          pairs.unstaged, .new, in: segment.worktree, style: DiffStyle.addedCharacters)
      }
    }
    if !index.left.isEmpty { made.left.sources = [index.left] }
    if !index.right.isEmpty { made.right.sources = [index.right] }
    return made
  }
}
