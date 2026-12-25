import OrbeEditorCore

extension DiffRows {
  struct SideCharacters {
    var left = SurfaceCharacters()
    var right = SurfaceCharacters()
  }

  struct LayeredPairs {
    var staged = LinePairs()
    var unstaged = LinePairs()
    var stagedInWorktree = LinePairs()
  }

  static func sideCharacters(_ pairs: LinePairs) -> SideCharacters {
    var made = SideCharacters()
    made.left.document.append(pairs, .old, style: DiffStyle.removedCharacters)
    made.right.document.append(pairs, .new, style: DiffStyle.addedCharacters)
    return made
  }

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
