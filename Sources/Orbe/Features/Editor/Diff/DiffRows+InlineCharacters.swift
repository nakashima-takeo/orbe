import OrbeEditorCore

extension DiffRows {
  struct InlineCharacters {
    var characters = SurfaceCharacters()
    var inserted = InsertedCharacters()
  }

  static func inlineCharacters(_ pairs: LinePairs) -> InlineCharacters {
    var made = InlineCharacters()
    made.characters.document.append(pairs, .new, style: DiffStyle.addedCharacters)
    made.inserted.document.append(pairs, into: .new, from: 0, style: DiffStyle.removedCharacters)
    return made
  }

  static func layeredInlineCharacters(
    _ segments: [DiffLayers.Segment], _ pairs: LayeredPairs
  ) -> InlineCharacters {
    var made = InlineCharacters()
    var head = (characters: SurfaceCharacters.Rows(), inserted: InsertedCharacters.Rows())
    for segment in segments {
      let document: LinePairs
      let source: (index: Int, offset: Int)
      switch segment.kind {
      case .staged: (document, source) = (pairs.stagedInWorktree, (0, 0))
      case .unstaged:
        (document, source) = (
          pairs.unstaged, (0, segment.head.lowerBound - segment.index.lowerBound)
        )
      case .overlap:
        (document, source) = (pairs.unstaged, (1, 0))
        head.characters.append(
          pairs.staged, .old, in: segment.head, style: DiffStyle.removedCharacters)
        head.inserted.append(
          pairs.staged, into: .old, in: segment.head, from: 1, style: DiffStyle.addedCharacters)
      }
      made.characters.document.append(
        document, .new, in: segment.worktree, style: DiffStyle.addedCharacters)
      made.inserted.document.append(
        document, into: .new, in: segment.worktree, from: source.index, movedBy: source.offset,
        style: DiffStyle.removedCharacters)
    }
    if !head.characters.isEmpty { made.characters.sources = [head.characters] }
    if !head.inserted.isEmpty { made.inserted.sources = [head.inserted] }
    return made
  }
}
