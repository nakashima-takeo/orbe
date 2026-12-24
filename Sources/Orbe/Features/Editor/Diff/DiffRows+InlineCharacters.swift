import OrbeEditorCore

/// インラインの面で、まとまった行に出す変わった字を、行の対から作る純関数。文書の行に出す対には、増えた字の範囲と、差し込む消えた
/// 字を置く。重なりの上段の対（HEAD の行）には、消えた字の範囲と、差し込む増えた字を置く。並びには依らない。
extension DiffRows {
  /// インラインの面の、字の範囲と、行の中へ差し込む字。
  struct InlineCharacters {
    var characters = SurfaceCharacters()
    var inserted = InsertedCharacters()
  }

  /// 2 層——まとまった行は新しい側の文書の行で、消えた字は出どころ 0（古い側）の行から取る。
  static func inlineCharacters(_ pairs: LinePairs) -> InlineCharacters {
    var made = InlineCharacters()
    made.characters.document.append(pairs, .new, style: DiffStyle.addedCharacters)
    made.inserted.document.append(pairs, into: .new, from: 0, style: DiffStyle.removedCharacters)
    return made
  }

  /// 3 層——出どころ 0 は HEAD、1 は index。重なりの外の index の行は HEAD か作業ツリーの行と同じ中身なので、重なりの外の字はどれも
  /// HEAD の行から取る。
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
